"""翻訳エージェントの起動。python -m agent.main start（開発中は dev）"""

import os
from pathlib import Path

from livekit.agents import AgentServer, AutoSubscribe, JobContext, cli

from .glossary import Glossary
from .interpreter import Interpreter
from .models import create_model, engine_name

GLOSSARY = os.environ.get("GLOSSARY_PATH") or Path(__file__).parent.parent / "glossary.json"

server = AgentServer()


@server.rtc_session(agent_name="translator")
async def translator(ctx: JobContext) -> None:
    await ctx.connect(auto_subscribe=AutoSubscribe.AUDIO_ONLY)
    interpreter = Interpreter(ctx.room, Glossary.load(GLOSSARY), engine_name(), create_model)
    ctx.add_shutdown_callback(interpreter.aclose)
    interpreter.start()


if __name__ == "__main__":
    engine_name()  # 設定の誤りは、最初の通話ではなく起動時に知らせる
    Glossary.load(GLOSSARY)
    cli.run_app(server)
