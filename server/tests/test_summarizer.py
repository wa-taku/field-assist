import json
from pathlib import Path
from types import SimpleNamespace

import pytest
from aiohttp import test_utils, web
from google.genai import errors, types

from agent import languages
from api import summarizer, try_report
from api.config import Config, SummaryConfig, summary_config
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
    call, reminder = prompt(CALL).split("\n\n")
    background, first, second = map(json.loads, call.splitlines())
    assert reminder == summarizer.REMINDER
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


SAMPLES = sorted((Path(__file__).parent.parent / "samples").glob("*.json"))


async def test_stand_in_model_works_after_the_supporter_changed():
    """日本語と英語で話した後、中国語の支援者に替わった通話。"""
    call = Call([*CALL.captions, CALL.captions[0] | {
        "id": "c", "language": "zh", "translation": "压力表显示0.35。"}], "w", ["ja", "en", "zh"])
    result = await summarize(FakeModel(), call)
    assert result["summary"]["ja"].startswith("テスト用")
    assert result["summary"]["zh"].startswith("这是测试用")
    assert result["items"][2]["texts"]["zh"] == "压力表显示0.35。"


@pytest.mark.parametrize("code", languages.NAMES)
async def test_stand_in_model_works_in_every_language(code):
    call = Call(CALL.captions, "w", ["ja", code])
    assert set((await summarize(FakeModel(), call))["summary"]) == {"ja", code}


async def test_samples_can_be_tried_without_google():
    call, _ = try_report.load(next(p for p in SAMPLES if p.stem == "pump"))
    text = try_report.markdown(await summarize(FakeModel(), call), call)
    assert "## ja" in text and "### 行った作業" in text and "冷却水ポンプ" in text


@pytest.mark.parametrize("ja, en, unproven", [
    ("3号機を止めた", "Stopped machine 3.", False),           # 番号は、別の字幕で話している
    ("弁V-12を閉めた", "Closed V-12", False),
    ("4号機を止めた", "Stopped machine 4", True),             # 通話のどこにもない番号
    ("3号機を45で締めた", "Tightened machine 3 to 45", True),  # 測った値は、もとの字幕だけと照らす
    ("3号機は12本", "Machine 3 has 12 bolts", True),
    ("3号機は0.3", "Machine 3 reads 0.3", True),
    ("ポンプは0.3", "Pump 0.3", True),
])
def test_names_of_machines_may_come_from_another_caption(ja, en, unproven):
    captions = [{"id": f"c{i}", "speaker": "w", "source_language": "ja", "language": "en", "source": said,
                 "translation": "-", "terms": []}
                for i, said in enumerate(["3号機とV-12です。45です。0.3です。", "止めました。"], 1)]
    result = check(answer(("done", [2], ja, en)), Call(captions, "w", ["ja", "en"]))
    assert [i["unproven"] for i in result["items"]] == [unproven]


def test_samples_are_graded_by_heading():
    sample = {"must": [{"about": "a", "text": "札", "kinds": ["remaining"]}],
              "never": [{"about": "b", "text": "45"}], "captions": []}
    item = lambda kind, text: {"kind": kind, "captions": [], "texts": {"ja": text}}
    good = {"summary": {"ja": "済み"}, "items": [item("remaining", "札を付ける")]}
    bad = {"summary": {"ja": "45で締めた"}, "items": [item("done", "札を付けた")]}
    assert [ok for ok, _ in try_report.grade(good, sample)] == [True, True, True]
    assert [ok for ok, _ in try_report.grade(bad, sample)] == [False, False, True]


def test_copied_captions_are_noticed():
    captions = [{"id": "c1", "source": "終わりました。閉めました。", "translation": "Done. I closed it."}]

    def content(ja, en):
        return {"items": [{"captions": ["c1"], "texts": {"ja": ja, "en": en}}]}

    sample = {"captions": captions}
    assert try_report.copied(content("終わりました。閉めました", "Done. I closed it."), sample) == 1
    assert try_report.copied(content("弁を閉めた。", "The worker closed the valve."), sample) == 0
    assert try_report.copied({"items": []}, sample) == 0


async def local_model(aiohttp_reply, status=200):
    """OpenAI互換の窓口の代わり。"""
    asked = []

    async def handle(request):
        asked.append(await request.json())
        return web.json_response(aiohttp_reply, status=status)
    app = web.Application()
    app.router.add_post("/v1/chat/completions", handle)
    server = test_utils.TestServer(app)
    await server.start_server()
    model = summarizer.create_model(SummaryConfig(
        engine="local", model="small", url=str(server.make_url("/v1"))))
    return server, model, asked


async def test_local_model_gets_the_same_request():
    content = answer(("finding", [1], "圧力は0.35", "Pressure is 0.35"))
    server, model, asked = await local_model(
        {"choices": [{"finish_reason": "stop", "message": {"content": content}}]})
    async with server:
        result = await summarize(model, CALL)
    assert result["items"][0]["captions"] == ["a"]
    [body] = asked
    assert body["model"] == "small"
    assert [m["content"] for m in body["messages"]] == [summarizer.INSTRUCTION, prompt(CALL)]
    schema = body["response_format"]["json_schema"]["schema"]
    assert schema == summarizer.answer_schema(["ja", "en"])


@pytest.mark.parametrize("reply, status", [
    ({"error": "圧力計"}, 500),
    ({"choices": [{"finish_reason": "length", "message": {"content": "{"}}]}, 200)])
async def test_unfinished_local_answers_are_not_saved(reply, status):
    server, model, _ = await local_model(reply, status)
    async with server:
        with pytest.raises(SummaryError) as e:
            await summarize(model, CALL)
    assert "圧力計" not in str(e.value)


def test_local_model_needs_an_address_and_a_name():
    with pytest.raises(RuntimeError, match="SUMMARY_URL"):
        summary_config({"SUMMARY_ENGINE": "local"})
    config = summary_config({"SUMMARY_ENGINE": "local", "SUMMARY_MODEL": "m",
                             "SUMMARY_URL": "http://localhost:11434/v1/"})
    assert config.url == "http://localhost:11434/v1"


@pytest.mark.parametrize("said, wrote, unproven", [
    ("足場の三段目の板が割れています", "3段目の板が割れている", False),
    ("八個のうち二個が緩んでいます", "8個のうち2個", False),
    ("二十五本あります", "25本", False),
    ("Two of the eight are loose", "8個のうち2個", False),
    ("八個のうち二個が緩んでいます", "8個のうち3個", True)])
def test_spelled_out_numbers_count_as_said(said, wrote, unproven):
    call = Call([caption("a", "w", said, "")], "w", ["ja"])
    [item] = check(json.dumps({"summary": [{"language": "ja", "text": "要約した"}], "items": [
        {"kind": "finding", "captions": [1], "texts": [{"language": "ja", "text": wrote}]}]}),
        call)["items"]
    assert item["unproven"] is unproven


@pytest.mark.parametrize("code, text, wrong", [
    ("ja", "请接通电源，然后告诉我现在的温度。", True),  # 小さいモデルが実際に間違えた例
    ("zh", "60度を下回るまで，请不要恢复运行。", True),
    ("ja", "I stopped the pump.", True),
    ("en", "ポンプを止めた", True),
    ("ja", "ポンプを止めた", False),
    ("ja", "圧力計 0.35 MPa", False),
    ("ja", "Modbusの設定", False),
    ("zh", "更换了インバーター", False),
    ("en", 'A sign says "立入禁止"', False),
    ("th", "ปิดปั๊มแล้ว", False),
    ("ar", "تم إيقاف المضخة", False)])
def test_texts_in_the_wrong_language_are_refused(code, text, wrong):
    call = Call([caption("a", "w", "0.35, 60", "0.35")], "w", [code])
    reply = json.dumps({"summary": [{"language": code, "text": text}], "items": []})
    if wrong:
        with pytest.raises(SummaryError, match="another language"):
            check(reply, call)
    else:
        assert check(reply, call)["summary"] == {code: text}
