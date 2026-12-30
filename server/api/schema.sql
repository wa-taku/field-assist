-- 会社などの単位。配信と履歴は、同じ組織の人だけに見せる
CREATE TABLE IF NOT EXISTS organizations (
    id          text PRIMARY KEY,
    name        text NOT NULL,
    invite_hash text UNIQUE,     -- 招待コードそのものは保存しない
    created_at  timestamptz NOT NULL DEFAULT now()
);

-- 支援者が、映像の1枚を国外のAIに送って質問してよいか。会社の了承を得てから有効にする
ALTER TABLE organizations ADD COLUMN IF NOT EXISTS assist boolean NOT NULL DEFAULT false;

CREATE TABLE IF NOT EXISTS members (
    user_id         text PRIMARY KEY,
    organization_id text NOT NULL REFERENCES organizations (id) ON DELETE CASCADE,
    name            text NOT NULL,
    joined_at       timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS broadcasts (
    id               text PRIMARY KEY,
    broadcaster_id   text NOT NULL,
    broadcaster_name text NOT NULL,
    created_at       timestamptz NOT NULL DEFAULT now(),
    ended_at         timestamptz,
    end_reason       text
);

-- 録画と字幕を残すか、終了から何日残すか。日数がNULLなら自動では消さない
ALTER TABLE broadcasts
    ADD COLUMN IF NOT EXISTS organization_id text NOT NULL DEFAULT 'default',
    ADD COLUMN IF NOT EXISTS portrait        boolean NOT NULL DEFAULT false,
    ADD COLUMN IF NOT EXISTS keep_recording  boolean NOT NULL DEFAULT false,
    ADD COLUMN IF NOT EXISTS recording_days  integer,
    ADD COLUMN IF NOT EXISTS keep_captions   boolean NOT NULL DEFAULT false,
    ADD COLUMN IF NOT EXISTS captions_days   integer;

-- 翻訳に伝える、作業の場面と内容。内容は自由に書けるので、配信が終わったら消す
ALTER TABLE broadcasts
    ADD COLUMN IF NOT EXISTS scene text,
    ADD COLUMN IF NOT EXISTS topic text NOT NULL DEFAULT '';

-- AIに質問した回数。質問と答えそのものは残さない
ALTER TABLE broadcasts ADD COLUMN IF NOT EXISTS questions integer NOT NULL DEFAULT 0;

-- 通話をせずに、その日AIに質問した回数。1人に1行だけ持ち、日が変わったら数え直す
CREATE TABLE IF NOT EXISTS solo_questions (
    user_id text PRIMARY KEY,
    day     date NOT NULL,
    count   integer NOT NULL
);

-- その日、声の質問を文字にした回数
ALTER TABLE solo_questions ADD COLUMN IF NOT EXISTS heard integer NOT NULL DEFAULT 0;

-- 1人が同時に行える配信は1つ
CREATE UNIQUE INDEX IF NOT EXISTS one_live_broadcast_per_user
    ON broadcasts (broadcaster_id) WHERE ended_at IS NULL;

-- 複数の支援者に対応できるよう、参加者は配信ごとに何人でも記録できる形にしておく
CREATE TABLE IF NOT EXISTS participants (
    broadcast_id text NOT NULL REFERENCES broadcasts (id) ON DELETE CASCADE,
    user_id      text NOT NULL,
    name         text NOT NULL,
    role         text NOT NULL CHECK (role IN ('broadcaster', 'supporter')),
    language     text NOT NULL,
    state        text NOT NULL CHECK (state IN ('reserved', 'joined', 'left')),
    livekit_sid  text,          -- 古い接続の退出通知を、新しい接続と取り違えないために使う
    changed_at   timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (broadcast_id, user_id)
);

-- 実際に通話に入った時刻。履歴は、入ったことのある人だけに見せる
ALTER TABLE participants ADD COLUMN IF NOT EXISTS joined_at timestamptz;
CREATE INDEX IF NOT EXISTS participants_by_user ON participants (user_id);

-- 録画係が落ちたり、支援者が長く抜けたりすると、1つの配信に複数の録画ができる
CREATE TABLE IF NOT EXISTS recordings (
    id           text PRIMARY KEY,
    broadcast_id text NOT NULL REFERENCES broadcasts (id) ON DELETE CASCADE,
    path         text NOT NULL,
    state        text NOT NULL CHECK (state IN ('recording', 'stopping', 'saved', 'failed')),
    started_at   timestamptz NOT NULL DEFAULT now(),
    seconds      double precision,
    bytes        bigint
);
CREATE INDEX IF NOT EXISTS recordings_by_broadcast ON recordings (broadcast_id);

-- 録画係が引き受けた時刻と、最後に様子を知らせてきた時刻。引き受けるまではNULL
ALTER TABLE recordings
    ADD COLUMN IF NOT EXISTS claimed_at timestamptz,
    ADD COLUMN IF NOT EXISTS seen_at    timestamptz;

CREATE TABLE IF NOT EXISTS captions (
    broadcast_id    text NOT NULL REFERENCES broadcasts (id) ON DELETE CASCADE,
    id              text NOT NULL,
    speaker         text NOT NULL,
    source_language text NOT NULL,
    language        text NOT NULL,
    source          text NOT NULL,
    translation     text NOT NULL,
    terms           jsonb NOT NULL,
    spoken_at       timestamptz NOT NULL,
    PRIMARY KEY (broadcast_id, id)
);

-- 通話の要約と作業報告。字幕から作るので、字幕と一緒に消す
CREATE TABLE IF NOT EXISTS reports (
    broadcast_id text PRIMARY KEY REFERENCES broadcasts (id) ON DELETE CASCADE,
    state        text NOT NULL CHECK (state IN ('working', 'saved', 'failed')),
    attempts     integer NOT NULL DEFAULT 1,
    changed_at   timestamptz NOT NULL DEFAULT now(),
    model        text,   -- 作ったモデル
    content      jsonb   -- 言語ごとの文と、もとになった字幕のID
);
