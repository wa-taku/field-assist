"""翻訳エージェントの起動。python -m agent.main start（開発中は dev）"""

import os
from pathlib import Path

from livekit.agents import AgentServer, AutoSubscribe, JobContext, cli

from .glossary import Glossary
from .interpreter import Interpreter
from .models import create_model, engine_name

GLOSSARY = os.environ.get("GLOSSARY_PATH") or Path(__file__).parent.parent / "glossary.json"

# LiveKit Cloudの記録機能は、録音・字幕・ログを国外に保存する。プロジェクトの設定にかかわらず使わない
NO_RECORDING = {"audio": False, "transcript": False, "traces": False, "logs": False}

MAX_CALLS = int(os.environ.get("MAX_CALLS_PER_AGENT", "10"))


def load(server: AgentServer) -> float:
    """担当中の通話の数で、空き具合を決める。

    既定ではマシン全体のCPU使用率を使うため、ほかの処理で混んでいるだけで通話を断ってしまう。
    """
    return min(len(server.active_jobs) / MAX_CALLS, 1.0)


server = AgentServer(load_fnc=load, load_threshold=0.99)


@server.rtc_session(agent_name="translator")
async def translator(ctx: JobContext) -> None:
    ctx.init_recording(NO_RECORDING)
    await ctx.connect(auto_subscribe=AutoSubscribe.AUDIO_ONLY)
    interpreter = Interpreter(ctx.room, Glossary.load(GLOSSARY), engine_name(), create_model,
                              leave=lambda: ctx.shutdown("duplicate"))
    ctx.add_shutdown_callback(interpreter.aclose)
    interpreter.start()


if __name__ == "__main__":
    engine_name()  # 設定の誤りは、最初の通話ではなく起動時に知らせる
    Glossary.load(GLOSSARY)
    cli.run_app(server)
