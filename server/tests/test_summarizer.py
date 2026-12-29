import json
from pathlib import Path
from types import SimpleNamespace

import pytest
from google.genai import errors, types

from api import summarizer, try_report
from api.config import Config, SummaryConfig
from api.summarizer import Call, FakeModel, GeminiModel, SummaryError, check, prompt, summarize


def caption(id, speaker, source, translation, terms=()):
    return {"id": id, "speaker": speaker, "source": source, "translation": translation,
            "source_language": "ja" if speaker == "w" else "en",
            "language": "en" if speaker == "w" else "ja", "terms": list(terms)}


CALL = Call([
    caption("a", "w", "圧力計は０．３５です。", "The gauge reads 0.35.",
            [{"source": "圧力計", "target": "pressure gauge"}]),
    caption("b", "s", "Do not open the valve yet.", "まだバルブを開けないでください。"),
], broadcaster_id="w", languages=["ja", "en"], setting="Pumps and valves.")


def texts(ja, en):
    return [{"language": "ja", "text": ja}, {"language": "en", "text": en}]


def answer(*items, summary=("要約", "Summary")):
    return json.dumps({"summary": texts(*summary), "items": [
        {"kind": kind, "captions": captions, "texts": texts(ja, en)}
        for kind, captions, ja, en in items]})


def test_prompt_has_roles_and_terms_but_no_ids():
    background, first, second = map(json.loads, prompt(CALL).splitlines())
    assert background["write_in"] == {"ja": "日本語", "en": "English"}
    assert background["setting"] == "Pumps and valves."
    assert background["correct_translations_of_terms"] == ["圧力計 = pressure gauge"]
    assert first == {"no": 1, "speaker": "worker", "said": "圧力計は０．３５です。",
                     "translated": "The gauge reads 0.35."}
    assert second["speaker"] == "supporter"


def test_items_are_tied_to_the_captions():
    result = check(answer(
        ("finding", [1], "圧力は0.35", "Pressure is 0.35"),
        ("instruction", [2, 2, 9], "バルブを開けない", "Keep the valve closed"),
        ("done", [], "交換した", "Replaced it"),           # もとになった字幕がない
        ("done", [0, 7], "交換した", "Replaced it"),       # 存在しない字幕
        ("advice", [1], "気をつける", "Be careful")), CALL)  # 決めた見出しにない
    assert [(i["kind"], i["captions"], i["unproven"]) for i in result["items"]] == [
        ("finding", ["a"], False), ("instruction", ["b"], False)]


@pytest.mark.parametrize("ja, en, unproven", [
    ("圧力は0.350", "Pressure is 0.35", False),
    ("圧力は0.53", "Pressure is 0.35", True),   # どれか1つの言語だけが誤っていても見つける
    ("2回測って0.35", "Measured twice: 0.35", True)])
def test_numbers_nobody_said_are_marked(ja, en, unproven):
    [item] = check(answer(("finding", [1], ja, en)), CALL)["items"]
    assert item["unproven"] is unproven


def test_numbers_must_come_from_the_captions_the_item_is_based_on():
    [item] = check(answer(("finding", [2], "0.35だった", "It was 0.35")), CALL)["items"]
    assert item["unproven"]
    result = check(answer(summary=("0.35だった", "It was 0.36")), CALL)
    assert result["summary_unproven"]


def test_thousands_separators_do_not_matter():
    call = Call([caption("a", "w", "1,200回転です", "1200 rpm")], "w", ["ja", "en"])
    [item] = check(answer(("finding", [1], "1200回転", "1,200 rpm")), call)["items"]
    assert not item["unproven"]


def test_broken_answers_are_refused_without_repeating_them():
    one_language = {"summary": [{"language": "ja", "text": "秘密"}], "items": []}
    for broken in ('{"summary": "秘密"}', "秘密", json.dumps(one_language)):
        with pytest.raises(SummaryError) as e:
            check(broken, CALL)
        assert "秘密" not in str(e.value)


async def test_too_long_calls_are_refused():
    call = Call([caption("a", "w", "あ" * summarizer.MAX_LETTERS, "a")], "w", ["ja"])
    with pytest.raises(SummaryError):
        await summarize(FakeModel(), call)


class Gemini(GeminiModel):
    """Googleへの通信だけを置き換える。"""

    def __init__(self, reply):
        super().__init__(SummaryConfig(engine="gemini", project="demo"))
        self.asked = {}

        async def generate_content(**request):
            self.asked = request
            if isinstance(reply, Exception):
                raise reply
            return reply

        async def aclose():
            pass
        self.__dict__["_client"] = SimpleNamespace(aio=SimpleNamespace(
            models=SimpleNamespace(generate_content=generate_content), aclose=aclose))


def reply(text, reason=types.FinishReason.STOP):
    return types.GenerateContentResponse(candidates=[types.Candidate(
        finish_reason=reason, content=types.Content(parts=[types.Part(text=text)]))])


async def test_gemini_is_asked_for_a_fixed_shape():
    model = Gemini(reply(answer(("finding", [1], "圧力は0.35", "Pressure is 0.35"))))
    result = await summarize(model, CALL)
    assert result["items"][0]["texts"]["en"] == "Pressure is 0.35"
    assert model.asked["model"] == "gemini-helium"
    config = model.asked["config"]
    assert config.response_mime_type == "application/json"
    languages = config.response_json_schema["properties"]["summary"]["items"]["properties"]["language"]
    assert languages["enum"] == ["ja", "en"]
    await model.aclose()


@pytest.mark.parametrize("bad", [
    reply("{", types.FinishReason.MAX_TOKENS), reply("", types.FinishReason.SAFETY),
    types.GenerateContentResponse(candidates=[]),
    errors.ClientError(429, {"error": {"message": "圧力計", "status": "RESOURCE_EXHAUSTED"}})])
async def test_unfinished_answers_are_not_saved(bad):
    with pytest.raises(SummaryError) as e:
        await summarize(Gemini(bad), CALL)
    assert "圧力計" not in str(e.value)


def test_summary_settings(monkeypatch):
    for name, value in {"DATABASE_URL": "x", "LIVEKIT_URL": "x", "LIVEKIT_API_KEY": "x",
                        "LIVEKIT_API_SECRET": "x", "SESSION_SECRET": "x" * 32,
                        "ACCESS_CODE": "x"}.items():
        monkeypatch.setenv(name, value)
    for name in ("SUMMARY_ENGINE", "GOOGLE_CLOUD_PROJECT", "ENTRA_TENANT_ID", "SUMMARY_MODEL"):
        monkeypatch.delenv(name, raising=False)
    assert Config.from_env().summary is None  # 指定しなければ、外に何も送らない
    monkeypatch.setenv("SUMMARY_ENGINE", "gemini")
    with pytest.raises(RuntimeError, match="GOOGLE_CLOUD_PROJECT"):
        Config.from_env()
    monkeypatch.setenv("GOOGLE_CLOUD_PROJECT", "demo")
    assert Config.from_env().summary.location == "global"
    monkeypatch.setenv("SUMMARY_ENGINE", "gemni")
    with pytest.raises(RuntimeError, match="SUMMARY_ENGINE"):
        Config.from_env()


async def test_sample_call_can_be_tried_without_google():
    call = try_report.load_call(str(Path(__file__).parent.parent / "samples/call.json"))
    text = try_report.markdown(await summarize(FakeModel(), call), call)
    assert "## ja" in text and "### 行った作業" in text and "冷却水ポンプ" in text
