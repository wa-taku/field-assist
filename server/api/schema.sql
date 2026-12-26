CREATE TABLE IF NOT EXISTS broadcasts (
    id               text PRIMARY KEY,
    broadcaster_id   text NOT NULL,
    broadcaster_name text NOT NULL,
    created_at       timestamptz NOT NULL DEFAULT now(),
    ended_at         timestamptz,
    end_reason       text
);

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
