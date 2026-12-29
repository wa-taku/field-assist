"""現場の騒音と用語の測定のテスト。Geminiにはつながない。"""

import csv
import json
import wave

import numpy as np
import pytest

from agent import check, field
from agent.glossary import GLOSSARY, contains, load_scenes

DATA = field.load_field()
TERMS = {t["id"]: t for t in DATA["terms"]}
LINES = {x["id"]: x for x in DATA["lines"]}


def tone(seconds: float, size: int = 8000) -> np.ndarray:
    return (size * np.sin(np.arange(int(seconds * check.RATE)) * 0.1)).astype(np.int16)


def test_the_test_sentences_match_the_terms():
    assert len(TERMS) == len(DATA["terms"]) and 30 <= len(TERMS) <= 50
    assert DATA["scene"] in {s["id"] for s in load_scenes(GLOSSARY)}
    for term in TERMS.values():
        assert all(term[x] for x in ("ja", "en", "zh"))
    for line in LINES.values():
        for t in line["terms"]:
            assert contains(line["ja"], TERMS[t]["ja"]), (line["id"], t)


def test_candidates_agree_with_the_glossary_used_in_calls():
    used = {t["id"]: t for t in json.loads(GLOSSARY.read_text("utf-8"))["terms"]}
    for name in TERMS.keys() & used.keys():
        assert TERMS[name] == used[name]


@pytest.mark.parametrize("name, target, said, notes", [
    ("f12", "en", "Do not open the valve until the pressure drops to 0.3 megapascals.", ""),
    ("f12", "en", "Open the valve when the pressure drops to 0.3 megapascals.", "否定・条件"),
    ("f12", "en", "Do not open the valve until the pressure drops to 3 megapascals.", "数値"),
    ("f12", "zh", "压力降到0.3兆帕之前，不要打开阀门。", ""),
    ("f10", "en", "Don't turn on the power yet.", ""),
    ("f10", "en", "Do not turn on the power.", "否定・条件"),
    ("f10", "zh", "先不要接通电源。", ""),
    ("f16", "en", "Stop.", ""),
    ("f13", "en", "Only retighten the top two bolts.", "用語: 増し締め"),  # 登録は retightening
    ("f01", "en", "Turn off the breaker on the distribution board.", "用語: 遮断器"),
    ("f01", "en", "", "訳なし、用語: 配電盤 / 遮断器"),
])
def test_translations_are_judged(name, target, said, notes):
    assert field.judge(LINES[name], TERMS, target, "", said).notes == notes


@pytest.mark.parametrize("kind", field.NAMES)
@pytest.mark.parametrize("snr", [10, 0])
def test_noise_is_added_at_the_asked_level(kind, snr):
    said = np.concatenate([np.zeros(check.RATE, np.int16), tone(2)])
    added = field.mixer((kind, snr), [tone(1), tone(1.5)], {})(said) - said
    ratio = field.level(said) / (np.sqrt(np.mean(added ** 2)) / 32768)
    assert 20 * np.log10(ratio) == pytest.approx(snr, abs=0.1)


async def test_recorded_voices_are_used_and_levelled(tmp_path):
    (tmp_path / "voices").mkdir()
    for name, size in (("a", 1000), ("b", 20000)):
        with wave.open(str(tmp_path / "voices" / f"{name}.wav"), "wb") as f:
            f.setnchannels(1)
            f.setsampwidth(2)
            f.setframerate(check.RATE)
            f.writeframes(tone(1, size).tobytes())
    voices = await field.prepare_voices([{"id": "a", "ja": "小さい声"}, {"id": "b", "ja": "大きい声"}],
                                        tmp_path, local=False)
    assert [round(field.level(v), 2) for v in voices.values()] == [field.SPEECH_LEVEL] * 2


def test_pickup_counts_lost_and_cut_speech():
    lines = [check.Line("a", 2, 4), check.Line("b", 8, 10), check.Line("c", 14, 16)]
    r = field.Pickup(lines, sent=[(1.5, 4.5), (8.5, 10.5), (20, 23)])
    assert ([x.text for x in r.lost], [x.text for x in r.cut]) == (["c"], ["b"])
    assert r.outside == pytest.approx(3)


def test_the_sheet_has_room_for_a_persons_judgement(tmp_path):
    r = check.Result(lines=[check.Line(LINES["f16"]["ja"], 1, 2, 1.0, True)],
                     heard=[(2, "止めて。")], translated=[(2.5, "Stop.")])
    runs = {(field.QUIET, field.WITH): [r, check.Result(error="x")]}
    field.write_sheet(tmp_path / "s.csv", [LINES["f16"]], TERMS, "en", runs)
    rows = list(csv.DictReader((tmp_path / "s.csv").open(encoding="utf-8-sig")))
    assert [(x["文"], x["訳"], x["人の判定（○/△/×）"]) for x in rows] == [("f16", "Stop.", "")]
    # つながらなかった回は、聞き落としに数えない
    assert "| 静か | あり | 0/1 | 0/1 | − | − | 1/1 | − | 1/2 |" in field.translate_table(
        [LINES["f16"]], TERMS, "en", runs)
