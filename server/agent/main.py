"""翻訳エージェントの起動。python -m agent.main start（開発中は dev）"""

import json
import logging
import os

from livekit.agents import AgentServer, AutoSubscribe, JobContext, cli

from . import VERSION, google_federation
from .archive import CaptionArchive, RoomWatch, fetch_context
from .glossary import GLOSSARY, Glossary
from .interpreter import Interpreter
from .models import create_model, engine_name, split_name

# LiveKit Cloudの記録機能は、録音・字幕・ログを国外に保存する。プロジェクトの設定にかかわらず使わない
NO_RECORDING = {"audio": False, "transcript": False, "traces": False, "logs": False}

log = logging.getLogger("agent")

MAX_CALLS = int(os.environ.get("MAX_CALLS_PER_AGENT", "10"))


def create_archive(ctx: JobContext) -> CaptionArchive | None:
    """字幕の履歴を残す設定の通話なら、保存先を用意する。"""
    if not json.loads(ctx.job.metadata or "{}").get("keep_captions"):
        return None
    api_url = os.environ.get("API_URL")
    if not api_url:
        log.error("API_URL is not set; captions will not be saved")
        return None
    return CaptionArchive(api_url, os.environ["LIVEKIT_API_SECRET"], ctx.room.name)


def load(server: AgentServer) -> float:
    """担当中の通話の数で、空き具合を決める。

    既定ではマシン全体のCPU使用率を使うため、ほかの処理で混んでいるだけで通話を断ってしまう。
    """
    return min(len(server.active_jobs) / MAX_CALLS, 1.0)


# 通話の終わりに、残りの字幕を保存し終えるまで待つ
server = AgentServer(load_fnc=load, load_threshold=0.99, shutdown_process_timeout=20)


@server.rtc_session(agent_name="translator")
async def translator(ctx: JobContext) -> None:
    ctx.init_recording(NO_RECORDING)
    await ctx.connect(auto_subscribe=AutoSubscribe.AUDIO_ONLY)
    context, options = {}, {}
    if api_url := os.environ.get("API_URL"):
        secret = os.environ["LIVEKIT_API_SECRET"]
        options["roomy"] = room_watch = RoomWatch(api_url, secret, ctx.room.name)
        ctx.add_shutdown_callback(room_watch.aclose)
        context = await fetch_context(api_url, secret, ctx.room.name)
    glossary = Glossary.load(GLOSSARY, context.get("scene"), context.get("topic", ""))
    interpreter = Interpreter(ctx.room, glossary, engine_name(), create_model,
                              leave=lambda: ctx.shutdown("duplicate"),
                              archive=create_archive(ctx), **options)
    ctx.add_shutdown_callback(interpreter.aclose)
    interpreter.start()
    log.info("translator version %s", VERSION)


if __name__ == "__main__":
    engine_name(), split_name()  # 設定の誤りは、最初の通話ではなく起動時に知らせる
    Glossary.load(GLOSSARY)
    google_federation.configure()
    cli.run_app(server)
