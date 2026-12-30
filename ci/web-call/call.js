// ブラウザ版で通話し、片方の回線だけを切って戻す。戻った後に続けられるかと、切れている間の知らせを確かめる。
//
// 配信する側は日本語、見る側は英語で使う。回線を切れるのは、net.sh で作った回線の中で動かすブラウザだけ。
// 使い方（管理者の権限で）: node call.js 記録を置くフォルダ [回線を切る側（worker、supporter）]
// CHROME: ブラウザの場所　PAGE: アプリの場所
const { chromium } = require('playwright-core');
const { execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');

const out = path.resolve(process.argv[2] || '.');
const page = process.env.PAGE || 'http://localhost:8080';
const chrome = process.env.CHROME || '/usr/bin/google-chrome';
const net = (what) => execFileSync(path.join(__dirname, 'net.sh'), [what], { stdio: 'inherit' });
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
const began = Date.now();
const say = (...words) => console.log(((Date.now() - began) / 1000).toFixed(1).padStart(6), ...words);
const problems = [];

/** 8秒に1回、1秒だけ鳴る音。テスト用の翻訳は、これを声とみなす。 */
function voice(file, late) {
  const rate = 16000, length = rate * 8, bytes = Buffer.alloc(44 + length * 2);
  bytes.write('RIFF', 0); bytes.writeUInt32LE(36 + length * 2, 4); bytes.write('WAVEfmt ', 8);
  bytes.writeUInt32LE(16, 16); bytes.writeUInt16LE(1, 20); bytes.writeUInt16LE(1, 22);
  bytes.writeUInt32LE(rate, 24); bytes.writeUInt32LE(rate * 2, 28); bytes.writeUInt16LE(2, 32); bytes.writeUInt16LE(16, 34);
  bytes.write('data', 36); bytes.writeUInt32LE(length * 2, 40);
  for (let i = 0; i < rate; i++) {
    bytes.writeInt16LE(Math.round(9000 * Math.sin((2 * Math.PI * 300 * i) / rate)), 44 + (late * rate + i) * 2);
  }
  fs.writeFileSync(file, bytes);
  return file;
}

class Person {
  static async open(name, { locale, late, cuttable }) {
    const me = new Person();
    me.name = name;
    let executablePath = chrome;
    if (cuttable) {
      executablePath = path.join(out, 'chrome.sh');
      fs.writeFileSync(executablePath, `#!/bin/sh\nexec ip netns exec phone ${chrome} "$@"\n`, { mode: 0o755 });
    }
    me.browser = await chromium.launch({
      executablePath,
      args: ['--use-fake-ui-for-media-stream', '--use-fake-device-for-media-stream', '--no-proxy-server',
        `--use-file-for-fake-audio-capture=${voice(path.join(out, `${name}.wav`), late)}`,
        '--autoplay-policy=no-user-gesture-required'],
    });
    const context = await me.browser.newContext({
      viewport: { width: 390, height: 844 }, locale, permissions: ['camera', 'microphone'],
    });
    me.page = await context.newPage();
    me.page.on('pageerror', (error) => problems.push(`${name}: ${error.message}`));
    me.page.on('console', (line) => fs.appendFileSync(path.join(out, `${name}.log`), `${line.text()}\n`));
    await me.page.goto(page);
    // 画面の文字を読めるように、読み上げ用の印を出させる
    await me.page.waitForSelector('flt-semantics-placeholder', { state: 'attached', timeout: 60000 });
    await me.page.evaluate(() => document.querySelector('flt-semantics-placeholder').click());
    await me.page.waitForSelector('flt-semantics', { state: 'attached' });
    await sleep(1000);
    return me;
  }

  /** 画面にある言葉（写して使える文字は、入力欄の値になっている）のうち、合うもの。いちばん小さい部品（外側の枠ではなく、ボタンそのもの）を選ぶ。 */
  look(pattern) {
    return this.page.evaluate((source) => {
      const found = [...document.querySelectorAll('flt-semantics, flt-semantics input, flt-semantics textarea')]
        .filter((e) => new RegExp(source, 'm').test(e.getAttribute('aria-label') || e.value || e.textContent))
        .map((e) => e.getBoundingClientRect()).filter((r) => r.width > 0 && r.height > 0)
        .sort((a, b) => a.width * a.height - b.width * b.height)[0];
      return found && { x: found.x + found.width / 2, y: found.y + found.height / 2 };
    }, pattern);
  }

  /** 出る（shown が false なら消える）まで待ち、かかった秒数を返す。 */
  async expect(pattern, { seconds = 15, shown = true } = {}) {
    const from = Date.now();
    while (Boolean(await this.look(pattern)) !== shown) {
      if (Date.now() - from > seconds * 1000) {
        await this.describe('期待と違う');
        throw Error(`${this.name}: 「${pattern}」が${seconds}秒待っても${shown ? '出ない' : '消えない'}`);
      }
      await sleep(100);
    }
    const took = (Date.now() - from) / 1000;
    say(`○ ${this.name}: 「${pattern}」が${shown ? '出た' : '消えた'}（${took.toFixed(1)}秒）`);
    return took;
  }

  async tap(pattern) {
    await this.expect(pattern);
    const at = await this.look(pattern);
    await this.page.mouse.click(at.x, at.y);
    await sleep(800);
  }

  async write(pattern, text) {
    await this.tap(pattern);
    await this.page.keyboard.type(text);
    await sleep(300);
  }

  async describe(title) {
    const words = await this.page.evaluate(() => [...document.querySelectorAll('flt-semantics')]
      .filter((e) => !e.querySelector('flt-semantics')).map((e) => e.getAttribute('aria-label') || e.textContent));
    say(`画面（${this.name}、${title}）:`, [...new Set(words)].filter(Boolean).join(' | ').replace(/\n/g, ' ').slice(0, 900));
    await this.page.screenshot({ path: path.join(out, `${title}-${this.name}.png`) });
  }
}

/**
 * 回線を切っている間に [during] を行い、必ず元に戻す。
 *
 * [callsLater] なら、通話の接続だけを遅れて戻す。すぐに戻すと、LiveKitの部品が同じ接続に戻れることがあり、
 * アプリが入り直すところを確かめられない。スマートフォンでは、入り直すことの方が多い。
 */
async function cutFor(seconds, during, { callsLater = false } = {}) {
  net('cut');
  const from = Date.now();
  say(`★ 回線を切った（${seconds}秒）`);
  try {
    await during();
    await sleep(Math.max(0, seconds * 1000 - (Date.now() - from)));
  } finally {
    if (callsLater) net('cut-calls');
    net('heal');
    if (callsLater) {
      await sleep(4000);
      net('heal-calls');
    }
    say('★ 回線を戻した');
  }
}

async function call(cuttable) {
  const names = { worker: '配信側', supporter: '見る側' };
  say(`== ${names[cuttable]}の回線を切る`);
  const [worker, supporter] = await Promise.all([
    Person.open(names.worker, { locale: 'ja-JP', late: 0, cuttable: cuttable === 'worker' }),
    Person.open(names.supporter, { locale: 'en-US', late: 4, cuttable: cuttable === 'supporter' }),
  ]);
  try {
    await worker.write('^名前', 'Worker');
    await worker.write('^アクセスコード', 'dev-code');
    await worker.tap('^サインイン$');
    await supporter.write('^Your name', 'Supporter');
    await supporter.write('^Access code', 'dev-code');
    await supporter.tap('^Sign in$');
    await worker.tap('^配信する');
    await worker.tap('^配信を開始$');
    await supporter.tap('^Watch');
    await supporter.tap('Worker');
    await Promise.all([worker.expect('^翻訳中', { seconds: 30 }), supporter.expect('^Translating ', { seconds: 30 })]);
    await sleep(10000); // 2人とも1回は話す
    await Promise.all([worker.describe('通話中'), supporter.describe('通話中')]);

    if (cuttable === 'worker') {
      await cutFor(27, async () => {
        await supporter.expect('^The video is frozen');
        await worker.expect('^オフラインです');
        await supporter.expect('^The other person is offline', { seconds: 20 });
        await Promise.all([worker.describe('圏外'), supporter.describe('相手が圏外')]);
      }, { callsLater: true });
      // 直す前は、15秒たっても戻らないことがあった（app/web/index.html）
      await worker.expect('相手に届いていません', { seconds: 10, shown: false });
      await Promise.all([worker.expect('^翻訳中', { seconds: 10 }), supporter.expect('^Translating ', { seconds: 10 })]);
      await worker.expect('^オフラインの間の発言');
      await supporter.expect('^The video is frozen', { shown: false });
      await supporter.expect('^The other person is offline', { shown: false });
      // つながっても、使い回したマイクとカメラが止まっていると、相手には何も届かない
      await supporter.expect('^The other person is speaking', { seconds: 20 });
      await sleep(5000);
      await supporter.expect('^The video is frozen', { shown: false });
    } else {
      await cutFor(15, async () => {
        await worker.expect('^相手がオフラインです', { seconds: 20 });
        await supporter.expect('^You’re offline');
      });
      await supporter.expect('aren’t reaching the other person', { seconds: 10, shown: false });
      await Promise.all([worker.expect('^翻訳中', { seconds: 10 }), supporter.expect('^Translating ', { seconds: 10 })]);
      await worker.expect('^相手がオフラインです', { shown: false });
      await supporter.expect('^Said while you were offline');
      await worker.expect('^相手が話しています', { seconds: 20 });
    }
    await Promise.all([worker.describe('戻った後'), supporter.describe('戻った後')]);
    await supporter.tap('^End$');
    await supporter.expect('^Call ended');

    if (cuttable === 'supporter') {
      await supporter.tap('^Back$');
      await supporter.tap('^Back$');
      await askAlone(supporter);
    }
  } finally {
    await Promise.all([worker.browser.close(), supporter.browser.close()]);
  }
}

/** 通話をせずに、写真についてAIに聞く。圏外の間は預かり、つながると自分で送る。 */
async function askAlone(person) {
  await person.tap('^Ask AI');
  await person.tap('^Take photo$');
  await person.expect('^Read the gauge$');
  await cutFor(20, async () => {
    await person.tap('^Read the gauge$');
    await person.expect('^Waiting for a connection', { seconds: 25 });
    await person.expect('^You’re offline');
    await person.describe('質問を預かっている');
  });
  await person.expect('^Waiting for a connection', { seconds: 20, shown: false });
  await person.expect('これはテスト用の答えです'); // テスト用のAIは、いつも日本語で答える
  await person.describe('預かった質問の答え');
}

(async () => {
  let failed = 0;
  for (const who of process.argv[3] ? [process.argv[3]] : ['worker', 'supporter']) {
    try {
      await call(who);
      say('結果: 成功');
    } catch (error) {
      failed++;
      say('結果: 失敗', error.message);
    }
  }
  if (problems.length) say('× 画面の中で起きた誤り:', problems.join(' / '));
  process.exit(failed || problems.length ? 1 : 0);
})();
