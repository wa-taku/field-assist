"""Geminiに接続せずに確認できるテスト: python -m unittest"""

import asyncio
import json
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace as NS

import numpy as np

import engines
import run
import scoring

TESTSET, TERMS = run.load()
GLOSSARY = {t["id"]: t for t in TERMS}
FAST = engines.Timing(quiet_s=0.3, no_output_s=0.6, max_tail_s=3, stt_quiet_s=0.3)


def tone(seconds: float, rate: int) -> np.ndarray:
    return (8000 * np.sin(np.arange(int(seconds * rate)) * 0.3)).astype("<i2")


class Scoring(unittest.TestCase):
    def test_reference_translations_score_full_marks(self):
        for item in TESTSET["items"]:
            for lang in scoring.LANGS:
                with self.subTest(item=item["id"], lang=lang):
                    s = scoring.score(item, lang, lang, item[lang], item[lang], GLOSSARY,
                                      TESTSET["units"])
                    self.assertEqual(s["terms_ok"], s["terms_total"])
                    self.assertEqual(s["terms_heard"], s["terms_total"])
                    self.assertEqual(s["numbers_ok"], s["numbers_total"])
                    self.assertFalse(s["negation_suspect"])

    def test_numbers(self):
        for lang, text, expected in [
            ("en", "thirty-five newton meters", {35}),
            ("en", "zero point zero five", {0.05}),
            ("en", "point six megapascals", {0.6}),
            ("en", "twelve thousand parts", {12000}),
            ("en", "12 thousand parts", {12000}),
            ("en", "fifteen hundred rpm", {1500}),
            ("en", "one thousand five hundred", {1500}),
            ("en", "two hundred and five", {205}),
            ("en", "number three and number five", {3, 5}),
            ("en", "three, five", {3, 5}),
            ("en", "12,000 parts at 200-volt", {12000, 200}),
            ("ja", "三十五ニュートンメートル", {35}),
            ("ja", "1万2千個", {12000}),
            ("ja", "１．５倍", {1.5}),
            ("zh", "零点零五毫米", {0.05}),
            ("zh", "两百伏", {200}),
            ("zh", "一千五百转", {1500}),
            ("zh", "一万两千个", {12000}),
        ]:
            with self.subTest(text=text):
                self.assertLessEqual(expected, scoring.extract_numbers(text, lang))

    def test_wrong_number_or_unit_is_caught(self):
        item = next(i for i in TESTSET["items"] if i["id"] == "n01")
        for text in ["The tightening torque is 53 newton meters.",
                     "The tightening torque is 35 megapascals."]:
            s = scoring.score(item, "ja", "en", "", text, GLOSSARY, TESTSET["units"])
            self.assertEqual(s["numbers_ok"], 0)

    def test_reversed_negation_is_flagged(self):
        item = next(i for i in TESTSET["items"] if i["id"] == "p01")
        for lang, text in [("en", "Please turn on the power."), ("zh", "请接通电源。"),
                           ("ja", "まず電源を入れてください。必ずです。")]:
            s = scoring.score(item, "ja", lang, "", text, GLOSSARY, TESTSET["units"])
            self.assertTrue(s["negation_suspect"], text)

    def test_contains(self):
        self.assertTrue(scoring.contains("Two Check-Valves.", "check valve"))
        self.assertTrue(scoring.contains("35Nmです", "N·m"))
        self.assertTrue(scoring.contains("ロックアウト タグアウト", "ロックアウト・タグアウト"))
        self.assertFalse(scoring.contains("environment", "Nm"))


class FakeSession:
    """声が終わってから、台本どおりのメッセージを返す。"""

    def __init__(self, script):
        self.script, self.sent, self.ended = script, 0, asyncio.Event()

    async def send_realtime_input(self, *, audio):
        self.sent += 1
        if not any(audio.data):
            self.ended.set()

    async def receive(self):
        await self.ended.wait()
        for fields in self.script:
            base = dict(input_transcription=None, output_transcription=None, model_turn=None,
                        interim_input_transcription=None)
            yield NS(server_content=NS(**(base | fields)))
        self.script = []
        await asyncio.sleep(60)


class FakeClient:
    def __init__(self, script=(), llm="", speech=b""):
        self.session, self.configs = FakeSession(list(script)), []
        outer = self

        class Connect:
            def __init__(self, *, model, config):
                outer.configs.append(config)

            async def __aenter__(self):
                return outer.session

            async def __aexit__(self, *exc):
                return False

        async def generate_content(**kw):
            self.llm_call = kw
            return NS(text=llm)

        async def generate_content_stream(**kw):
            async def chunks():
                part = NS(inline_data=NS(data=speech, mime_type="audio/L16;rate=24000"))
                yield NS(candidates=[NS(content=NS(parts=[part]))])
            return chunks()

        self.aio = NS(live=NS(connect=Connect),
                      models=NS(generate_content=generate_content,
                                generate_content_stream=generate_content_stream))


def audio_message(pcm: bytes) -> dict:
    return {"model_turn": NS(parts=[NS(inline_data=NS(data=pcm))])}


class Engines(unittest.TestCase):
    def test_playout_ignores_silence_and_waits_for_previous_audio(self):
        p = engines.Playout()
        silence = np.zeros(engines.OUT_RATE // 2, dtype="<i2")
        self.assertFalse(p.push(silence.tobytes(), 10.0))
        self.assertTrue(p.push(tone(1.0, engines.OUT_RATE).tobytes(), 10.1))
        self.assertAlmostEqual(p.first, 10.5, places=2)
        self.assertAlmostEqual(p.last, 11.5, places=2)

    def test_live_translate(self):
        speech = tone(0.5, engines.OUT_RATE).tobytes()
        client = FakeClient([{"input_transcription": NS(text="配電盤")},
                             {"output_transcription": NS(text="distribution ")},
                             audio_message(speech), {"output_transcription": NS(text="board")}])
        prompt = engines.glossary_prompt(TERMS, "ja", "en")
        o = asyncio.run(engines.live_translate(client, engines.Models(), tone(0.4, engines.IN_RATE),
                                               "en", prompt, FAST))
        self.assertEqual((o.heard, o.translated), ("配電盤", "distribution board"))
        self.assertGreater(o.first_audio_s, 0.4)
        self.assertGreater(o.finish_s, 0.5)
        config = client.configs[0]
        self.assertEqual(config.translation_config.target_language_code, "en")
        self.assertIn('"配電盤" as "distribution board"', config.system_instruction)
        self.assertIn('Keep "Modbus" untranslated', config.system_instruction)

    def test_live_translate_with_no_output_ends(self):
        o = asyncio.run(engines.live_translate(FakeClient(), engines.Models(),
                                               tone(0.2, engines.IN_RATE), "zh", None, FAST))
        self.assertEqual((o.translated, o.first_audio_s), ("", None))

    def test_cascade(self):
        stt = FakeClient([{"interim_input_transcription": NS(text="軸受")},
                          {"input_transcription": NS(text="軸受にグリース")}])
        main = FakeClient(llm="Grease the bearing.", speech=tone(0.3, engines.OUT_RATE).tobytes())
        o = asyncio.run(engines.cascade(stt, main, engines.Models(), tone(0.3, engines.IN_RATE),
                                        "ja", "en", TERMS, FAST))
        self.assertEqual((o.heard, o.translated), ("軸受にグリース", "Grease the bearing."))
        self.assertGreater(o.finish_s, 0)
        self.assertIn("軸受", stt.configs[0].input_audio_transcription.custom_vocabulary)
        self.assertEqual(main.llm_call["contents"], "軸受にグリース")

    def test_cascade_reports_translation_failure(self):
        stt = FakeClient([{"input_transcription": NS(text="軸受")}])
        with self.assertRaises(RuntimeError):
            asyncio.run(engines.cascade(stt, FakeClient(llm=""), engines.Models(),
                                        tone(0.2, engines.IN_RATE), "ja", "en", TERMS, FAST))


class Report(unittest.TestCase):
    def test_failures_are_counted_and_rerun_replaces_them(self):
        base = {"condition": "A", "src": "ja", "tgt": "en", "repeat": 1}
        good = {"error": None, "heard": "圧力計", "translated": "Read the pressure gauge.",
                "first_audio_s": 2.0, "finish_s": 3.0}
        rows = [base | {"id": "t02", "error": "x"}, base | {"id": "t02"} | good,
                base | {"id": "t03", "error": "x"}]
        with tempfile.TemporaryDirectory() as d:
            out = Path(d)
            (out / "results.jsonl").write_text("\n".join(map(json.dumps, rows)), "utf-8")
            text = run.report(TESTSET, TERMS, out)
            self.assertIn("| 1/1 (100%) | − | 0/1文 | 1/1 (100%) | 2.0秒 | 3.0秒 | 1/2 |", text)
            self.assertIn("t02", (out / "review.csv").read_text("utf-8-sig"))


if __name__ == "__main__":
    unittest.main()
