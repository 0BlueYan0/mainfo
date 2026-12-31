// End to end test of the NeoForge mod: a real server, protocol-level players and HTTP calls.
//
//   MAINFO_E2E_SERVER  folder of an installed NeoForge 21.1.172 server with online-mode=false.
//                       Its Mainfo data and player lists are deleted at every run, and so are the
//                       statistics of the players of this test.
//   MAINFO_E2E_JAVA    java of a Java 21
//   MAINFO_E2E_JAR     the mod, by default the one in mod/neoforge-1.21.1/build/libs
//   MAINFO_E2E_PORT    for the mod, by default 8765. Two servers need two to run at once
//
// With BlueMap in its mods folder the map is tested too. That needs `ip: "127.0.0.1"` in
// config/bluemap/webserver.conf and rendered maps of the overworld and the nether, and no others.
//
// With FTB Quests, FTB Teams and what they need in its mods folder the quests are tested too. The
// test brings its own quests: it deletes all of config/ftbquests/quests, and ftbquests and ftbteams in
// the world, at every run. It stops if there are chapters or reward tables that are not its own.
// Run it without FTB Quests as well: what only other mods do is tested there.
//
// Waking the widget needs port 443 on one of 127.0.0.2 to 127.0.0.9, where this test stands in for
// Apple. Without one, as on macOS or for a user of Linux without the right, the widget is not tested.
//
// Build both mods first: ./gradlew build :neoforge-1.21.1:probeJar
// The second is a probe that stands in for other mods. Run `npm install` in this folder once.
import { execFileSync, spawn } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import http2 from 'node:http2';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import mineflayer from 'mineflayer';
import * as Q from './quest-book.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const serverDir = required('MAINFO_E2E_SERVER');
const java = required('MAINFO_E2E_JAVA');
const jar = process.env.MAINFO_E2E_JAR ?? builtJar('libs');
const probeJar = builtJar('e2e');
const HTTP_PORT = Number(process.env.MAINFO_E2E_PORT ?? 8765);
const API = `http://127.0.0.1:${HTTP_PORT}`;
const PUBLIC = 'https://mainfo.example';

const at = (...parts) => path.join(serverDir, ...parts);
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));

function required(name) {
  const value = process.env[name];
  if (!value) {
    console.error(`Set ${name}. The top of run.mjs says what it is.`);
    process.exit(2);
  }
  return value;
}

function builtJar(folder) {
  const libs = path.join(here, '..', 'neoforge-1.21.1', 'build', folder);
  const jars = fs.existsSync(libs) ? fs.readdirSync(libs).filter((n) => n.endsWith('.jar')) : [];
  if (jars.length !== 1) {
    console.error(`Expected one jar in ${libs}, found ${jars.length}. Build first.`);
    process.exit(2);
  }
  return path.join(libs, jars[0]);
}

let failures = 0;
function check(name, ok, detail) {
  if (!ok) failures++;
  console.log(`${ok ? 'PASS' : 'FAIL'} ${name}${ok || detail === undefined ? '' : `  | ${JSON.stringify(detail)}`}`);
}

async function until(test, what, ms = 10000) {
  const start = Date.now();
  for (;;) {
    const value = await test();
    if (value) return value;
    if (Date.now() - start > ms) throw new Error(`timed out waiting for ${what}`);
    await sleep(50);
  }
}

// ---- the server ----

const properties = fs.readFileSync(at('server.properties'), 'utf8');
if (!/^online-mode=false$/m.test(properties)) {
  console.error('Refusing to use a server without online-mode=false: this test deletes data.');
  process.exit(2);
}
const gamePort = Number(/^server-port=(\d+)$/m.exec(properties)?.[1] ?? 25565);
const installed = at('mods', 'mainfo-e2e.jar');
const installedProbe = at('mods', 'mainfo-e2e-probe.jar');
const others = fs.existsSync(at('mods'))
  ? fs.readdirSync(at('mods')).filter((n) => n.endsWith('.jar') && !n.startsWith('mainfo-e2e'))
  : [];
if (others.length) console.log(`note: other mods are installed: ${others.join(', ')}`);

const blueMap = others.some((n) => /^bluemap/i.test(n));
if (!blueMap) console.log('note: BlueMap is not installed, so only its absence is tested');
const ftb = others.some((n) => /^ftb-?quests/i.test(n));
if (!ftb) console.log('note: FTB Quests is not installed, so only its absence is tested');

const argsFile = `libraries/net/neoforged/neoforge/21.1.172/${process.platform === 'win32' ? 'win' : 'unix'}_args.txt`;
let server = null;
let log = '';
let allLogs = '';
// logs/debug.log starts over at every start.
let debugLogs = '';

async function startServer(options = []) {
  log = '';
  const child = spawn(java, ['-Xmx2G', '-XX:ActiveProcessorCount=3', ...options, `@${argsFile}`, 'nogui'], { cwd: serverDir });
  for (const stream of [child.stdout, child.stderr]) {
    stream.on('data', (data) => { log += data; allLogs += data; });
  }
  // One that crashed is noticed by what does not happen, not by an error here.
  child.stdin.on('error', () => {});
  server = child;
  server.exited = new Promise((done) => child.on('exit', done));
  await until(() => /Done \(/.test(log) || child.exitCode !== null, 'the server to start', 180000);
  if (child.exitCode !== null) throw new Error('the server exited while starting');
  // With other mods this can be a while after the game is ready.
  await until(() => /Mainfo listens on|Mainfo is off/.test(log), 'Mainfo to start or give up', 30000);
  await sleep(500);
}

async function stopServer() {
  if (!server) return;
  const child = server;
  server = null;
  child.stdin.write('stop\n');
  const stopped = await Promise.race([child.exited.then(() => true), sleep(30000).then(() => false)]);
  check('the server stops within 30 seconds', stopped);
  if (!stopped) child.kill();
  await child.exited;
  debugLogs += fs.readFileSync(at('logs', 'debug.log'), 'utf8');
}

async function console_(command) {
  server.stdin.write(`${command}\n`);
  await sleep(1500);
}

// ---- players ----

const bots = {};

async function join(name, locale) {
  // The parser of mineflayer cannot read some recipe packets and would print each of them.
  const bot = mineflayer.createBot({ host: '127.0.0.1', port: gamePort, username: name, version: '1.21.1', auth: 'offline', hideErrors: true });
  if (ftb) {
    bot._client.on('state', (state) => {
      if (state === 'configuration') {
        bot._client.write('custom_payload', { channel: 'minecraft:register', data: Buffer.from(Q.CHANNELS.join('\0')) });
      }
    });
  }
  bot.seen = [];
  bot.on('message', (message) => bot.seen.push(message));
  bot.on('error', (e) => console.log(name, 'error', e.message));
  bot.gone = false;
  bot.on('end', () => { bot.gone = true; });
  let spawned = false;
  bot.once('spawn', () => { spawned = true; });
  await until(() => spawned, `${name} to join`, 30000);
  if (locale) {
    bot._client.write('settings', {
      locale, viewDistance: 2, chatFlags: 0, chatColors: true, skinParts: 127,
      mainHand: 1, enableTextFiltering: false, enableServerListing: true,
    });
  }
  bots[name] = bot;
  await sleep(1000);
  return bot;
}

async function leave(name) {
  const bot = bots[name];
  delete bots[name];
  bot.quit();
  await until(() => bot.gone, `${name} to leave`);
  await sleep(1500);
}

const texts = (bot) => bot.seen.map((m) => m.toString());
const containing = (bot, needle) => bot.seen.filter((m) => m.toString().includes(needle));
const clear = () => Object.values(bots).forEach((b) => { b.seen.length = 0; });

async function say(name, line, wait = 1500) {
  bots[name].chat(line);
  await sleep(wait);
}

// ---- the phone ----

async function call(token, method, route, body, headers = {}) {
  const response = await fetch(API + route, {
    method,
    headers: token ? { authorization: `Bearer ${token}`, ...headers } : headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await response.text();
  const type = response.headers.get('content-type') ?? '';
  return {
    status: response.status,
    retryAfter: response.headers.get('retry-after'),
    etag: response.headers.get('etag'),
    body: type.includes('json') && text ? JSON.parse(text) : text,
  };
}

const links = [];
const tokens = [];

async function pair(name) {
  clear();
  await say(name, '/mainfo pair');
  const link = texts(bots[name]).join('\n').match(/https:\/\/mainfo\.example\/pair\/[A-Za-z0-9_-]+/)?.[0];
  if (!link) throw new Error(`${name} got no pairing link: ${JSON.stringify(texts(bots[name]))}`);
  links.push(link);
  check(`the link of ${name} can be clicked`, containing(bots[name], '/pair/').some((m) => JSON.stringify(m.json).includes('open_url')),
    containing(bots[name], '/pair/').map((m) => m.json));
  const others_ = Object.keys(bots).filter((n) => n !== name && containing(bots[n], '/pair/').length);
  check(`only ${name} sees their pairing link`, others_.length === 0, others_);
  const page = await call(null, 'GET', link.slice(PUBLIC.length));
  const code = /<p class="code">([2-9A-HJKMNP-Z]{8})</.exec(page.body)?.[1];
  const paired = await call(null, 'POST', '/api/v1/pair', { code, deviceName: `${name} phone` });
  check(`${name} pairs with the link`, paired.status === 200 && paired.body.player.name === name, paired);
  tokens.push(paired.body.token);
  return paired.body.token;
}

/** Follows the stream of a phone. */
function follow(token, after = 0) {
  const phone = { events: [], closed: false };
  const abort = new AbortController();
  phone.stop = () => abort.abort();
  phone.ready = fetch(`${API}/api/v1/stream?after=${after}`, {
    headers: { authorization: `Bearer ${token}` }, signal: abort.signal,
  }).then((response) => {
    phone.status = response.status;
    (async () => {
      let buffer = '';
      const decoder = new TextDecoder();
      try {
        for await (const chunk of response.body) {
          buffer += decoder.decode(chunk, { stream: true });
          const lines = buffer.split('\n');
          buffer = lines.pop();
          for (const line of lines) {
            if (line.startsWith('data: ')) phone.events.push(JSON.parse(line.slice(6)));
          }
        }
      } catch {
        // Aborted or cut off, which is closed either way.
      }
      phone.closed = true;
    })();
  });
  return phone;
}

const history = async (token) => (await call(token, 'GET', '/api/v1/events?limit=200')).body.events;
const matching = (events, type, filter = () => true) => events.filter((e) => e.type === type && filter(e));

function filesContaining(folder, needle) {
  return fs.readdirSync(folder, { recursive: true, withFileTypes: true })
    .filter((entry) => entry.isFile())
    .map((entry) => path.join(entry.parentPath, entry.name))
    .filter((file) => fs.readFileSync(file, 'utf8').includes(needle));
}

// ---- preparation ----

const config = at('config', 'mainfo.properties');
const appleKey = 'mainfo-e2e.p8';

// A selector condition that is decided anew every time the game reads the selector.
const world = /^level-name=(.+?)\r?$/m.exec(properties)?.[1] ?? 'world';
const datapack = at(world, 'datapacks', 'mainfo-e2e');

function installDatapack() {
  fs.mkdirSync(path.join(datapack, 'data', 'mf', 'predicate'), { recursive: true });
  fs.writeFileSync(path.join(datapack, 'pack.mcmeta'), JSON.stringify({ pack: { pack_format: 48, description: 'Mainfo e2e' } }));
  fs.writeFileSync(path.join(datapack, 'data', 'mf', 'predicate', 'coin.json'), JSON.stringify({ condition: 'minecraft:random_chance', chance: 0.5 }));
}

function blueMapUrl() {
  const file = at('config', 'bluemap', 'webserver.conf');
  const port = blueMap ? /^\s*port:\s*(\d+)/m.exec(fs.readFileSync(file, 'utf8'))?.[1] : null;
  return `http://127.0.0.1:${port ?? 8100}`;
}

function prepare() {
  fs.rmSync(at('mainfo'), { recursive: true, force: true });
  for (const list of ['ops.json', 'whitelist.json', 'banned-players.json', 'banned-ips.json']) {
    fs.writeFileSync(at(list), '[]\n');
  }
  fs.mkdirSync(at('config'), { recursive: true });
  fs.writeFileSync(config, `public-url=${PUBLIC}\nbind=127.0.0.1\nport=${HTTP_PORT}\nretention-days=30\nbluemap-url=${blueMapUrl()}\n`);
  fs.mkdirSync(at('mods'), { recursive: true });
  fs.copyFileSync(jar, installed);
  fs.copyFileSync(probeJar, installedProbe);
  installDatapack();
  if (ftb) Q.installBook(serverDir, world);
}

// ---- the tests ----

async function portTaken() {
  console.log('-- the port is taken');
  const blocker = net.createServer((socket) => socket.destroy());
  await new Promise((done, fail) => blocker.once('error', fail).listen(HTTP_PORT, '127.0.0.1', done));
  try {
    await startServer();
    await join('BotA');
    check('players still join', true);
    clear();
    await say('BotA', '/mainfo pair');
    check('/mainfo pair says that it does not work', containing(bots.BotA, 'Mainfo is not running').length === 1, texts(bots.BotA));
    check('the log says why', /Mainfo is off[\s\S]*BindException/.test(log));
    await say('BotA', 'still playing');
    await console_('kill BotA');
    check('the game goes on', !/Exception in server tick|Exception caught during firing event/.test(log));
    await leave('BotA');
    await stopServer();
  } finally {
    blocker.close();
  }
}

async function main() {
  console.log('-- the mod');
  await startServer();
  await join('BotA');
  await join('BotB');
  await join('BotC', 'zh_tw');
  // Monsters would add deaths of their own, and the world remembers advancements of earlier runs.
  await console_('gamerule doMobSpawning false');
  await console_('kill @e[type=!player]');
  await console_('advancement revoke BotB everything');
  // What an earlier run gave them would count for the quests.
  await console_('clear @a');

  // Nobody has paired: nothing of this may be kept.
  await say('BotB', '/msg BotC unpaired-secret-1');
  await say('BotC', '/tell BotB unpaired-secret-2');

  const a = await pair('BotA');
  const phoneA = follow(a);
  await phoneA.ready;
  await sleep(1000);

  const status = await call(a, 'GET', '/api/v1/status');
  check('status lists who is online', status.status === 200
    && status.body.online.map((p) => p.name).sort().join() === 'BotA,BotB,BotC'
    && status.body.server.name === 'A Minecraft Server', status.body);
  // Offline players have no skin.
  const skins = await call(a, 'GET', '/api/v1/skins');
  check('skins leave out players without one', skins.status === 200 && JSON.stringify(skins.body) === '{"skins":{}}', skins);
  const noToken = await call(null, 'GET', '/api/v1/skins');
  check('skins need a token', noToken.status === 401, noToken);
  check('the start of the server is on the timeline', matching(phoneA.events, 'server_start').length === 1);
  for (const name of ['BotA', 'BotB', 'BotC']) {
    check(`${name} joining appears once`, matching(phoneA.events, 'join', (e) => e.player.name === name).length === 1);
  }

  await say('BotB', 'hello from the game');
  check('public chat appears once', matching(phoneA.events, 'chat', (e) => e.text === 'hello from the game' && e.source === 'game' && e.player.name === 'BotB').length === 1, phoneA.events);

  await console_('kill BotB');
  const deaths = matching(phoneA.events, 'death', (e) => e.player.name === 'BotB');
  check('a death appears once, with its translation key', deaths.length === 1
    && deaths[0].key === 'death.attack.genericKill' && deaths[0].args?.[0] === 'BotB' && deaths[0].text === 'BotB was killed', deaths);

  await console_('advancement grant BotB only minecraft:story/mine_stone');
  const earned = matching(phoneA.events, 'advancement');
  check('an announced advancement appears once', earned.length === 1 && earned[0].text === 'Stone Age'
    && earned[0].key === 'advancements.story.mine_stone.title', earned);
  await console_('advancement grant BotB only minecraft:recipes/misc/charcoal');
  check('a recipe unlock does not appear', matching(phoneA.events, 'advancement').length === 1);

  await console_('gamerule announceAdvancements false');
  await console_('advancement grant BotB only minecraft:story/upgrade_tools');
  await console_('gamerule announceAdvancements true');
  check('advancements stay off the timeline while not announced', matching(phoneA.events, 'advancement').length === 1);
  await console_('gamerule showDeathMessages false');
  await console_('kill BotB');
  await console_('gamerule showDeathMessages true');
  await console_('team add quiet');
  await console_('team modify quiet deathMessageVisibility never');
  await console_('team join quiet BotB');
  await console_('kill BotB');
  await console_('team remove quiet');
  check('deaths the game does not announce do not appear', matching(phoneA.events, 'death').length === 1, matching(phoneA.events, 'death'));

  // ---- from the app into the game ----
  clear();
  const sent = await call(a, 'POST', '/api/v1/chat', { text: 'hi from the phone' });
  await sleep(1500);
  check('the app sends public chat', sent.status === 202, sent);
  for (const name of ['BotA', 'BotB', 'BotC']) {
    check(`${name} sees the message from the app once`, containing(bots[name], '[手機] BotA: hi from the phone').length === 1, texts(bots[name]));
  }
  const chats = matching(await history(a), 'chat', (e) => e.text === 'hi from the phone');
  check('public chat from the app is stored once', chats.length === 1 && chats[0].source === 'app', chats);
  check('public chat from the app is streamed once', matching(phoneA.events, 'chat', (e) => e.text === 'hi from the phone').length === 1);

  clear();
  const whispered = await call(a, 'POST', '/api/v1/msg', { to: 'BotB', text: 'app-secret' });
  await sleep(1500);
  const got = containing(bots.BotB, 'app-secret');
  check('BotB gets the private message from the app, in the vanilla style', whispered.status === 202 && got.length === 1
    && got[0].translate === 'commands.message.display.incoming' && Boolean(got[0].italic) && got[0].color === 'gray',
  got.map((m) => m.json));
  check('nobody else sees it', containing(bots.BotA, 'app-secret').length === 0 && containing(bots.BotC, 'app-secret').length === 0);
  check('a private message from the app is stored once', matching(await history(a), 'msg', (e) => e.text === 'app-secret').length === 1);

  // ---- /msg in the game ----
  const c = await pair('BotC');
  const phoneC = follow(c);
  await phoneC.ready;
  // A phone that has not sent anything yet, so exactly its sixth message is one too many.
  const burst = [];
  for (let i = 1; i <= 6; i++) burst.push(await call(c, 'POST', '/api/v1/chat', { text: `burst ${i}` }));
  check('five messages at once are accepted', burst.slice(0, 5).every((r) => r.status === 202), burst);
  const wait = Number(burst[5].retryAfter);
  check('the sixth is told how many seconds to wait', burst[5].status === 429 && Number.isInteger(wait) && wait >= 1 && wait <= 10, burst[5]);
  await sleep(1500);
  clear();
  await say('BotB', '/msg BotA game-secret');
  check('the game still delivers /msg', containing(bots.BotA, 'game-secret').length === 1 && containing(bots.BotB, 'game-secret').length === 1);
  await say('BotB', '/tell BotA tell-secret');
  await say('BotB', '/w BotA w-secret');
  for (const text of ['game-secret', 'tell-secret', 'w-secret']) {
    check(`${text} reaches the receiver's phone once`, matching(phoneA.events, 'msg', (e) => e.text === text && e.player.name === 'BotB' && e.to.name === 'BotA' && e.source === 'game').length === 1);
    // In any kind of event, not only as a msg.
    check(`${text} does not reach a third phone`, !JSON.stringify(phoneC.events).includes(text)
      && !JSON.stringify(await history(c)).includes(text));
  }
  // Selectors need an operator.
  await console_('op BotA');
  await say('BotA', '/msg @a to-everyone-selector');
  await console_('deop BotA');
  const spread = matching(phoneA.events, 'msg', (e) => e.text === 'to-everyone-selector');
  check('/msg @a is kept per receiver, not for the sender themself', spread.map((e) => e.to.name).sort().join() === 'BotB,BotC', spread);
  check('the other receiver sees only their own', matching(phoneC.events, 'msg', (e) => e.text === 'to-everyone-selector').map((e) => e.to.name).join() === 'BotC');

  // A random selector picks again when the game sends the message, so nothing may be recorded.
  await console_('op BotA');
  clear();
  for (let i = 0; i < 12; i++) {
    await say('BotA', `/msg @r random-secret-${i}`, 150);
    await say('BotA', `/msg @a[sort = random,limit=1] sorted-secret-${i}`, 150);
  }
  await sleep(1500);
  await console_('deop BotA');
  check('the game delivers messages to random players', ['BotA', 'BotB', 'BotC']
    .some((n) => containing(bots[n], 'random-secret-').length > 0));
  for (const prefix of ['random-secret-', 'sorted-secret-']) {
    const stored_ = JSON.stringify([await history(a), await history(c)]);
    check(`no phone sees ${prefix}*`, !stored_.includes(prefix) && filesContaining(at('mainfo'), prefix).length === 0);
  }

  // So does a condition from a datapack, without the selector sorting at random.
  await console_('op BotA');
  clear();
  for (let i = 0; i < 20; i++) {
    await say('BotA', `/msg @a[predicate=mf:coin,name=!BotA] chance-secret-${i}`, 150);
  }
  await sleep(1500);
  const lucky = containing(bots.BotB, 'chance-secret-').length;
  check('the condition picks some messages for a player and not others', lucky > 0 && lucky < 20, lucky);
  check('no phone sees chance-secret-*', !JSON.stringify([await history(a), await history(c)]).includes('chance-secret-')
    && filesContaining(at('mainfo'), 'chance-secret-').length === 0);

  // A selector inside the message is resolved anew too, so the phone gets what was typed.
  clear();
  await say('BotA', '/msg BotB typed-secret @r');
  await console_('deop BotA');
  check('the game resolves a selector inside a message', containing(bots.BotB, 'typed-secret Bot').length === 1, texts(bots.BotB));
  const typed = matching(await history(a), 'msg', (e) => e.text.startsWith('typed-secret'));
  check('the phone gets the message as it was typed', typed.length === 1 && typed[0].text === 'typed-secret @r' && typed[0].to.name === 'BotB', typed);

  // ---- what other mods do ----
  clear();
  await say('BotB', 'cancel-chat team only');
  check('the probe cancels chat', containing(bots.BotC, 'team only').length === 0, texts(bots.BotC));
  check('cancelled chat is not recorded', !JSON.stringify(await history(a)).includes('team only'));
  await say('BotB', '/msg BotA cancel-command-secret');
  check('the probe cancels the command', containing(bots.BotA, 'cancel-command-secret').length === 0);
  check('a cancelled command is left alone', !JSON.stringify(await history(a)).includes('cancel-command-secret'));
  // FTB fails on a player without a connection, before the probe is through with its events.
  if (!ftb) {
    await console_('probe-fake-player');
    check('the probe acts as a fake player', log.includes('fake player events posted'));
    const fake = (await history(a)).filter((e) => e.player?.name === 'ProbeFake');
    check('a fake player is not on the timeline', fake.length === 0, fake);
  }

  clear();
  await say('BotB', '/msg Nobody lost-secret');
  check('an unknown name is answered as usual', bots.BotB.seen.some((m) => m.json && JSON.stringify(m.json).includes('argument.entity.notfound')), bots.BotB.seen.map((m) => m.json));
  await console_('msg BotA console-secret');
  check('the console is not recorded', matching(await history(a), 'msg', (e) => e.text === 'console-secret').length === 0);

  await leave('BotA');
  check('leaving appears once', matching(phoneA.events, 'leave', (e) => e.player.name === 'BotA').length === 1);
  check('status follows logouts at once', !(await call(a, 'GET', '/api/v1/status')).body.online.some((p) => p.name === 'BotA'));
  clear();
  await say('BotB', '/msg BotA offline-secret');
  check('/msg to an offline paired player shows the vanilla line', containing(bots.BotB, 'offline-secret').length === 1
    && containing(bots.BotB, 'offline-secret')[0].translate === 'commands.message.display.outgoing', texts(bots.BotB));
  check('the sender is not told that there is no such player', !bots.BotB.seen.some((m) => JSON.stringify(m.json).includes('argument.entity')));
  check('the offline player gets it on the phone once', matching(phoneA.events, 'msg', (e) => e.text === 'offline-secret').length === 1);
  await console_('op BotB');
  clear();
  await say('BotB', '/msg BotA later-secret @r');
  await console_('deop BotB');
  check('the line shown for an offline receiver is what was typed', containing(bots.BotB, 'later-secret @r').length === 1, texts(bots.BotB));
  const later = matching(phoneA.events, 'msg', (e) => e.text.startsWith('later-secret'));
  check('the offline receiver gets it as it was typed', later.length === 1 && later[0].text === 'later-secret @r', later);
  // The game reads a quoted name as the name.
  for (const [quote, kind] of [['"', 'double'], ["'", 'single']]) {
    clear();
    await say('BotB', `/msg ${quote}BotA${quote} quoted-secret-${kind}`);
    const lines = containing(bots.BotB, `quoted-secret-${kind}`);
    check(`/msg with a name in ${kind} quotes to an offline paired player shows the vanilla line`, lines.length === 1
      && lines[0].translate === 'commands.message.display.outgoing', texts(bots.BotB));
    const quoted = matching(phoneA.events, 'msg', (e) => e.text === `quoted-secret-${kind}`);
    check(`a name in ${kind} quotes reaches the phone once`, quoted.length === 1 && quoted[0].to.name === 'BotA', quoted);
  }
  await join('BotA');

  // ---- commands, in the language of the client ----
  clear();
  await say('BotC', '/mainfo devices');
  check('a Chinese client is answered in Chinese', containing(bots.BotC, '配對的裝置').length === 1, texts(bots.BotC));
  const idOfC = texts(bots.BotC).join('\n').match(/^([0-9a-f]{8}) /m)?.[1];
  clear();
  await say('BotB', `/mainfo devices revoke ${idOfC}`);
  check('nobody can remove the device of another player', containing(bots.BotB, 'no device with that id').length === 1
    && (await call(c, 'GET', '/api/v1/status')).status === 200, texts(bots.BotB));

  // ---- whitelist and bans ----
  await console_('whitelist on');
  check('a player off the whitelist is refused', (await call(c, 'GET', '/api/v1/status')).status === 403);
  await console_('whitelist add BotC');
  check('a listed player is allowed', (await call(c, 'GET', '/api/v1/status')).status === 200);
  await console_('op BotA');
  check('an admin is allowed like in the game', (await call(a, 'GET', '/api/v1/status')).status === 200);
  await console_('deop BotA');
  await console_('whitelist off');

  await console_('ban BotA');
  delete bots.BotA;
  check('a banned player gets 403', (await call(a, 'GET', '/api/v1/status')).status === 403);
  const banned = Date.now();
  await until(() => phoneA.closed, 'the stream of the banned player to close', 16000).catch(() => {});
  check('the stream of a banned player closes within 15 seconds', phoneA.closed, Date.now() - banned);
  await console_('pardon BotA');
  await join('BotA');
  check('a pardoned player is allowed again', (await call(a, 'GET', '/api/v1/status')).status === 200);

  const followC = follow(c);
  await followC.ready;
  clear();
  await say('BotC', `/mainfo devices revoke ${idOfC}`);
  check('a player removes their device', containing(bots.BotC, '已撤銷').length === 1, texts(bots.BotC));
  check('a removed device gets 401', (await call(c, 'GET', '/api/v1/status')).status === 401);
  await until(() => followC.closed, 'the stream of the removed device to close', 16000).catch(() => {});
  check('the stream of a removed device closes', followC.closed);
  phoneA.stop();
  phoneC.stop();

  // A folder where the temporary file goes makes saving fail.
  const b = await pair('BotB');
  clear();
  await say('BotB', '/mainfo devices');
  const idOfB = texts(bots.BotB).join('\n').match(/^([0-9a-f]{8}) /m)?.[1];
  fs.mkdirSync(at('mainfo', 'devices.json.tmp'));
  clear();
  await say('BotB', `/mainfo devices revoke ${idOfB}`);
  check('a removal that cannot be saved says that the device comes back',
    containing(bots.BotB, 'comes back after a restart').length === 1, texts(bots.BotB));
  check('that device is refused right away', (await call(b, 'GET', '/api/v1/status')).status === 401);
  fs.rmdirSync(at('mainfo', 'devices.json.tmp'));

  // ---- names that changed ----
  // Offline mode ties the UUID to the name, so a rename is made by changing the stored name.
  for (const name of Object.keys(bots)) await leave(name);
  await stopServer();
  const stored = () => JSON.parse(fs.readFileSync(at('mainfo', 'devices.json'), 'utf8'));
  const events = fs.readdirSync(at('mainfo', 'events'));
  check('the stop of the server is on the timeline', events.filter((n) => n.startsWith('events-'))
    .some((n) => fs.readFileSync(at('mainfo', 'events', n), 'utf8').includes('"server_stop"')), events);
  for (const text of ['unpaired-secret-1', 'unpaired-secret-2', 'lost-secret', 'console-secret']) {
    check(`${text} is nowhere in the data folder`, filesContaining(at('mainfo'), text).length === 0, filesContaining(at('mainfo'), text));
  }
  const rewrite = (name) => {
    const data = stored();
    data.players.find((p) => p.name === 'BotA' || p.name === 'OldName' || p.name === 'BotC').name = name;
    fs.writeFileSync(at('mainfo', 'devices.json'), JSON.stringify(data));
  };

  rewrite('OldName');
  fs.writeFileSync(config, `public-url=\nbind=127.0.0.1\nport=${HTTP_PORT}\nretention-days=30\n`);
  await startServer();
  await join('BotA');
  check('a login updates the name of a paired player', stored().players.some((p) => p.name === 'BotA'), stored().players);
  clear();
  await say('BotA', '/mainfo pair');
  check('without a public address /mainfo pair says what to set', containing(bots.BotA, 'public-url').length === 1
    && containing(bots.BotA, '/pair/').length === 0, texts(bots.BotA));
  await leave('BotA');
  await stopServer();

  // The paired player is stored as BotC, and then someone without a phone logs in with that name.
  rewrite('BotC');
  await startServer();
  await join('BotC');
  await join('BotB');
  await leave('BotC');
  clear();
  await say('BotB', '/msg BotC for-the-new-owner');
  check('a name seen on someone else no longer reaches the old owner',
    matching(await history(a), 'msg', (e) => e.text === 'for-the-new-owner').length === 0
    && bots.BotB.seen.some((m) => JSON.stringify(m.json).includes('argument.entity')), texts(bots.BotB));
  await leave('BotB');
  await stopServer();
}

async function map(token) {
  if (!blueMap) {
    const none = await call(token, 'GET', '/api/v1/map');
    check('without BlueMap there is no map', none.status === 404 && none.body.error === 'no_map', none);
    return;
  }
  // BlueMap starts its web server some time after the game is ready.
  const found = await until(async () => {
    const answer = await call(token, 'GET', '/api/v1/map');
    return answer.status === 200 && answer.body.players.length === 2 && answer;
  }, 'BlueMap to show both players', 60000);
  check('the maps are listed', found.body.maps.map((m) => m.id).sort().join() === 'world,world_the_nether', found.body.maps);
  const where = (body, name) => body.players.find((p) => p.name === name)?.map;
  check('both players are on the overworld', where(found.body, 'BotA') === 'world' && where(found.body, 'BotB') === 'world', found.body.players);
  // Something to stand on: the game kicks bots that hang in the air.
  await console_('execute in minecraft:the_nether run forceload add 8 8');
  await console_('execute in minecraft:the_nether run fill 7 100 7 9 102 9 minecraft:air');
  await console_('execute in minecraft:the_nether run fill 7 99 7 9 99 9 minecraft:stone');
  await console_('execute in minecraft:the_nether run tp BotB 8 100 8');
  await console_('execute in minecraft:the_nether run forceload remove 8 8');
  const moved = await until(async () => {
    const { body } = await call(token, 'GET', '/api/v1/map');
    return where(body, 'BotB') === 'world_the_nether' && body;
  }, 'BotB to be on the map of the nether').catch(() => null);
  check('a player in the nether is on its map, the other one is not', moved && where(moved, 'BotA') === 'world', moved);

  const session = await call(token, 'POST', '/api/v1/map/session');
  check('the app gets a cookie for the map', session.status === 200 && session.body.cookie.length === 43, session.status);
  tokens.push(session.body.cookie);
  const open = (route, cookie = session.body.cookie) => fetch(API + route, { headers: cookie ? { cookie: `mainfo_map=${cookie}` } : {} });
  check('the map needs the cookie', (await open('/map/', null)).status === 401 && (await open('/map/', 'x'.repeat(43))).status === 401);
  check('the cookie opens nothing else', (await open('/api/v1/status')).status === 401);
  const page = await open('/map/');
  check('the page of BlueMap comes through', page.status === 200 && (await page.text()).includes('BlueMap'), page.status);
  check('caches on the way may not keep it', /^private/.test(page.headers.get('cache-control') ?? ''), page.headers.get('cache-control'));
  const tiles = at('bluemap', 'web', 'maps', 'world', 'tiles', '1');
  const file = fs.readdirSync(tiles, { recursive: true }).find((n) => n.endsWith('.png'));
  const tile = await open(`/map/maps/world/tiles/1/${file.replaceAll('\\', '/')}`);
  const bytes = Buffer.from(await tile.arrayBuffer());
  check('a tile comes through unchanged', tile.status === 200 && bytes.equals(fs.readFileSync(path.join(tiles, file))), [file, tile.status, bytes.length]);
  // Not with fetch, which resolves the dots before it sends the path.
  const outside = await new Promise((done, fail) => {
    http.get({
      host: '127.0.0.1', port: HTTP_PORT, path: '/map/%2e%2e/%2e%2e/server.properties', headers: { cookie: `mainfo_map=${session.body.cookie}` },
    }, async (response) => {
      let body = '';
      for await (const part of response) body += part;
      done({ status: response.statusCode, path: response.req.path, body });
    }).on('error', fail);
  });
  // The answer of the mod itself, so the path did not get to BlueMap.
  check('nothing outside the map can be read', outside.status === 404 && outside.path.includes('%2e%2e') && outside.body === '{"error":"not_found"}', outside);
}

/** The mod does not connect to this machine, so nothing here can reach a notification service. */
async function notifications(token, other) {
  let connections = 0;
  const bark = net.createServer((socket) => { connections++; socket.destroy(); });
  await new Promise((done, fail) => bark.once('error', fail).listen(0, '127.0.0.1', done));
  try {
    const url = `https://127.0.0.1:${bark.address().port}/MainfoEndToEndKey`;
    tokens.push('MainfoEndToEndKey');
    const off = await call(token, 'GET', '/api/v1/push');
    check('notifications start off', off.status === 200 && JSON.stringify(off.body) === '{"methods":["bark"],"kinds":["msg","mention","follow","death","advancement","quest"],"state":"off"}', off);
    const plain = await call(token, 'POST', '/api/v1/push/test', { method: 'bark', url: url.replace('https', 'http'), language: 'en' });
    check('an address without https is refused', plain.status === 400 && plain.body.error === 'bad_url', plain);
    const tested = await call(token, 'POST', '/api/v1/push/test', { method: 'bark', url, language: 'en' });
    check('a test to an address inside the network fails', tested.status === 502 && tested.body.error === 'push_failed', tested);

    const settings = { method: 'bark', url, language: 'zh-Hant', msg: true, mention: true, follow: false, death: false, advancement: false, followed: [] };
    check('the settings are kept', (await call(token, 'PUT', '/api/v1/push', settings)).status === 204);
    const on = await call(token, 'GET', '/api/v1/push');
    check('the phone gets its settings back', on.body.state === 'on' && Object.entries(settings).every(([k, v]) => JSON.stringify(on.body[k]) === JSON.stringify(v)), on.body);
    check('another phone does not', (await call(other, 'GET', '/api/v1/push')).body.state === 'off');

    await leave('BotA');
    await say('BotB', '/msg BotA push-secret');
    // Longer than until the first time it tries again.
    await sleep(7000);
    check('the message is on the phone all the same', matching(await history(token), 'msg', (e) => e.text === 'push-secret').length === 1);
    check('nothing connected to the address inside the network', connections === 0, connections);

    check('notifications can be turned off', (await call(token, 'DELETE', '/api/v1/push')).status === 204
      && (await call(token, 'GET', '/api/v1/push')).body.state === 'off');
    check('the address of Bark is deleted', filesContaining(at('mainfo'), 'MainfoEndToEndKey').length === 0, filesContaining(at('mainfo'), 'MainfoEndToEndKey'));
  } finally {
    bark.close();
  }
}

async function mapAndNotifications() {
  console.log('-- the map and notifications');
  prepare();
  await startServer();
  await join('BotA');
  await join('BotB');
  // An earlier run may have left a player in the nether.
  await console_('execute in minecraft:overworld run spreadplayers 8 8 1 8 false BotA BotB');
  const a = await pair('BotA');
  const b = await pair('BotB');
  await map(a);
  if (!ftb) {
    const none = await call(a, 'GET', '/api/v1/quests?lang=en');
    check('without FTB Quests there are no quests', none.status === 404 && none.body.error === 'no_quests', none);
  }
  await notifications(a, b);
  await leave('BotB');
  await stopServer();
}

const hosts = 'mainfo-e2e.hosts';

/** The option with which Java finds no other machine by its name, but for those given. */
function onlyHosts(...others) {
  fs.writeFileSync(at(hosts), [`127.0.0.1 localhost ${os.hostname()}`, ...others, ''].join('\n'));
  return `-Djdk.net.hosts.file=${hosts}`;
}

/** Gives the server a key made up here, which Apple does not know. */
function installAppleKey() {
  const { privateKey } = crypto.generateKeyPairSync('ec', { namedCurve: 'P-256' });
  const pem = privateKey.export({ type: 'pkcs8', format: 'pem' });
  fs.writeFileSync(at(appleKey), pem);
  fs.appendFileSync(config, `apns-key-file=${appleKey}\napns-key-id=E2EKEY0000\napns-team-id=E2ETEAM000\n`);
  tokens.push(pem.split('\n')[2]);
  return pem;
}

/**
 * Nothing is sent here: no test is asked for, no widget registers, and nobody else is there who
 * could cause a notification. If the mod did all the same, it would not find Apple.
 */
async function apple() {
  console.log('-- notifications through Apple');
  prepare();
  const pem = installAppleKey();
  const alone = [onlyHosts()];
  const token = crypto.randomBytes(32).toString('hex');
  const key = crypto.randomBytes(32).toString('base64');
  // It is sent in uppercase once, below.
  tokens.push(token, token.toUpperCase(), key);
  const secrets = (answer) => [token, key].filter((t) => JSON.stringify(answer).toLowerCase().includes(t.toLowerCase()));

  await startServer(alone);
  await join('BotA');
  const a = await pair('BotA');
  const get = () => call(a, 'GET', '/api/v1/push');
  const put = (body) => call(a, 'PUT', '/api/v1/push', body);
  const off = await get();
  check('a server with a key offers both ways', off.status === 200 && JSON.stringify(off.body) === '{"methods":["bark","apns"],"apns":{"topic":"app.ccysoft.mainfo","environment":"production"},"kinds":["msg","mention","follow","death","advancement","quest"],"state":"off"}', off);

  const settings = {
    language: 'zh-Hant', msg: true, mention: true, follow: true, death: false, advancement: false, quest: true,
    followed: [{ uuid: 'b3a7d0c4-1e62-4f7f-8a35-90c1d2e3f405', name: 'Sam' }],
  };
  const refused = [
    await put({ method: 'apns', ...settings }),
    await put({ method: 'apns', token, ...settings }),
    await put({ method: 'apns', token: `${token.slice(0, -4)}/../`, key, ...settings }),
  ];
  check('an address that is not whole is refused', refused.every((r) => r.status === 400 && r.body.error === 'bad_request')
    && (await get()).body.state === 'off', refused);

  // The server keeps the token in lowercase, and the hash is of that.
  const kept = await put({ method: 'apns', token: token.toUpperCase(), key, ...settings });
  check('the settings for Apple are kept', kept.status === 204, kept);
  const hash = crypto.createHash('sha256').update(token).digest('hex');
  const right = (body, wanted) => body.method === 'apns' && body.tokenHash === hash
    && Object.entries(wanted).every(([k, v]) => JSON.stringify(body[k]) === JSON.stringify(v));
  const on = await get();
  check('the phone gets its settings back with the hash of its token', on.body.state === 'on' && right(on.body, settings), on.body);
  check('the answer has neither the token nor the key', secrets(on.body).length === 0, on.body);

  const changed = { ...settings, language: 'en', death: true, quest: false };
  check('the switches change without the address', (await put({ method: 'apns', ...changed })).status === 204);
  const after = await get();
  check('the address stays', after.body.state === 'on' && right(after.body, changed), after.body);
  await leave('BotA');
  await stopServer();

  // ---- the owner takes the key away and brings it back ----
  fs.rmSync(at(appleKey));
  await startServer(alone);
  check('the log says once that the key is missing', log.split('Notifications of the iPhone are off: apns-key-file does not exist').length === 2);
  const without = await get();
  check('without the key only Bark is left, and the phone is told', JSON.stringify(without.body.methods) === '["bark"]'
    && !('apns' in without.body) && without.body.state === 'failed' && right(without.body, changed), without.body);
  const late = await put({ method: 'apns', token, key, ...settings });
  check('nothing can be set for Apple then', late.status === 400 && late.body.error === 'bad_request', late);
  const widget = await call(a, 'PUT', '/api/v1/push/widget', widgetRequest(crypto.randomBytes(32).toString('hex')));
  check('nor can a widget register', widget.status === 400 && widget.body.error === 'bad_request'
    && registeredWidgets().length === 0, widget);
  await stopServer();

  fs.writeFileSync(at(appleKey), pem);
  await startServer(alone);
  const back = await get();
  check('with the key back it is on again', back.body.state === 'on' && right(back.body, changed) && secrets(back.body).length === 0, back.body);
  check('they can be turned off', (await call(a, 'DELETE', '/api/v1/push')).status === 204 && (await get()).body.state === 'off');
  const left = [token, key].flatMap((t) => filesContaining(at('mainfo'), t));
  check('the token and the key of the phone are deleted', left.length === 0, left);
  await stopServer();
}

// ---- the widget ----

/** What the app sends, from the sample its own tests use. */
const widgetRequest = (token) => ({
  ...JSON.parse(fs.readFileSync(path.join(here, '..', '..', 'protocol', 'samples', 'push-widget-request.json'), 'utf8')), token,
});

function registeredWidgets() {
  const file = at('mainfo', 'widgets.json');
  return fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, 'utf8')).devices : [];
}

/** Whether the mod still takes connections. Windows takes seconds to say that it does not. */
const answers = () => new Promise((done) => {
  const socket = net.connect(HTTP_PORT, '127.0.0.1');
  const end = (value) => { socket.destroy(); done(value); };
  socket.once('connect', () => end(true)).once('error', () => end(false)).setTimeout(1000, () => end(false));
});

const appleStore = 'mainfo-e2e.p12';
let fake = null;

/**
 * Stands in for Apple. The mod only ever connects to Apple's own name, so Java is told that this name
 * is here, and to trust nothing but the certificate made here: whatever goes wrong, nothing can get to
 * Apple. Null if there is no address to listen on.
 */
async function fakeApple() {
  const name = 'api.push.apple.com';
  const password = 'mainfo-e2e';
  fs.rmSync(at(appleStore), { force: true });
  execFileSync(java.replace(/java(\.exe)?$/i, 'keytool$1'), ['-genkeypair', '-alias', 'apple', '-keyalg', 'EC',
    '-groupname', 'secp256r1', '-dname', `CN=${name}`, '-ext', `SAN=dns:${name}`, '-validity', '2',
    '-storetype', 'PKCS12', '-keystore', at(appleStore), '-storepass', password], { stdio: 'pipe' });

  const wakes = [];
  const listener = http2.createSecureServer({ pfx: fs.readFileSync(at(appleStore)), passphrase: password }, async (request, response) => {
    const taken = answers();
    let body = '';
    for await (const part of request) body += part;
    response.writeHead(200).end();
    wakes.push({ method: request.method, path: request.url, headers: request.headers, body, answers: await taken });
  });
  // Not 127.0.0.1, whose port may be in use by something that has nothing to do with this.
  for (let n = 2; n < 10; n++) {
    const host = `127.0.0.${n}`;
    const open = await new Promise((done) => {
      listener.once('error', () => done(false));
      listener.listen(443, host, () => done(true));
    });
    if (!open) continue;
    return {
      wakes,
      options: [onlyHosts(`${host} ${name}`), `-Djavax.net.ssl.trustStore=${appleStore}`, `-Djavax.net.ssl.trustStorePassword=${password}`],
      close: () => listener.close(),
    };
  }
  return null;
}

async function widget() {
  console.log('-- the widget');
  prepare();
  fake = await fakeApple();
  if (!fake) {
    console.log('note: port 443 cannot be used here, so the widget is not tested');
    return;
  }
  const { wakes, options } = fake;
  installAppleKey();
  const token = crypto.randomBytes(32).toString('hex');
  tokens.push(token, token.toUpperCase());

  await startServer(options);
  await join('BotA');
  const a = await pair('BotA');
  const put = (body, device = a) => call(device, 'PUT', '/api/v1/push/widget', body);
  const right = widgetRequest(token);
  check('a widget needs the token of the phone', (await put(right, null)).status === 401);
  const refused = [
    await put({ ...right, topic: 'com.example.other' }),
    await put({ ...right, environment: 'sandbox' }),
    await put({ ...right, token: token.slice(1) }),
    await put({ ...right, token: `${token.slice(0, -4)}/../` }),
    await put({ topic: right.topic, environment: right.environment }),
  ];
  check('a widget Apple could not wake is refused', refused.every((r) => r.status === 400 && r.body.error === 'bad_request')
    && registeredWidgets().length === 0, refused);
  const kept = await put({ ...right, token: token.toUpperCase() });
  check('a widget registers', kept.status === 204 && kept.body === '' && registeredWidgets().map((d) => d.token).join() === token, [kept, registeredWidgets().length]);
  const push = await call(a, 'GET', '/api/v1/push');
  const answered = JSON.stringify([push, await call(a, 'GET', '/api/v1/status'), await call(a, 'GET', '/api/v1/events?limit=200')]);
  check('no answer has its token, and the notifications stay off', push.body.state === 'off' && !answered.toLowerCase().includes(token), push);

  const wanted = { 'apns-push-type': 'widgets', 'apns-topic': `${right.topic}.push-type.widgets`, 'apns-expiration': '0', 'apns-priority': '10' };
  const isWake = (w) => w?.method === 'POST' && w.path === `/3/device/${token}` && w.body === '{"aps":{"content-changed":true}}'
    && /^bearer [\w-]+\.[\w-]+\.[\w-]+$/.test(w.headers.authorization)
    && Object.entries(wanted).every(([k, v]) => w.headers[k] === v);
  // Those since the last call.
  const woken = () => wakes.splice(0);
  const first = async (what) => {
    await until(() => wakes.length > 0, what).catch(() => {});
    // Whatever comes right after it is one too many.
    await sleep(1500);
    return woken();
  };

  // ---- somebody comes and goes ----
  await say('BotA', 'nothing for a widget', 3000);
  const chat = woken();
  check('chat wakes no widget', chat.length === 0, chat);
  await join('BotB');
  const joined = await first('the widget to be woken');
  check('a player who joins wakes the widget once', joined.length === 1 && isWake(joined[0]) && joined[0].answers, joined);
  check('Apple is not told who it was', !/BotA|BotB/.test(JSON.stringify(joined)), joined);
  await leave('BotB');
  await leave('BotA');
  await sleep(1500);
  const soon = woken();
  check('the next change waits', soon.length === 0, soon);

  // ---- the server stops and starts ----
  await stopServer();
  const stopped = await first('the widget to be woken by the stop');
  check('the stop wakes it all the same, when the server no longer answers', stopped.length === 1 && isWake(stopped[0]) && !stopped[0].answers, stopped);
  await startServer(options);
  const started = await first('the widget to be woken by the start');
  check('it is still registered, and the start wakes it', started.length === 1 && isWake(started[0]) && started[0].answers, started);

  // ---- the phone is removed ----
  await join('BotA');
  clear();
  await say('BotA', '/mainfo devices');
  const id = texts(bots.BotA).join('\n').match(/^([0-9a-f]{8}) /m)?.[1];
  await say('BotA', `/mainfo devices revoke ${id}`);
  check('a removed phone cannot register', (await put(right)).status === 401);
  const left = filesContaining(at('mainfo'), token);
  check('its widget is forgotten', registeredWidgets().length === 0 && left.length === 0, left);
  woken();
  await leave('BotA');
  await stopServer();
  // The stop would wake any that was left, however short the time since the last one.
  await sleep(1500);
  const after = woken();
  check('nothing wakes it any more', after.length === 0, after);
}

// ---- who has played the longest ----

const PLAYING = ['Looker', 'Crafter'];
const AWAY = ['Still', 'Waver'];
// Two who are only in the statistics of the game. It never knew the name of the second.
const OLD = 'OldFolk';
const NAMELESS = 'Nameless';

/** The UUID the game gives a player in offline mode. */
function offlineUuid(name) {
  const hash = crypto.createHash('md5').update(`OfflinePlayer:${name}`).digest();
  hash[6] = (hash[6] & 0x0f) | 0x30;
  hash[8] = (hash[8] & 0x3f) | 0x80;
  return hash.toString('hex').replace(/^(.{8})(.{4})(.{4})(.{4})(.{12})$/, '$1-$2-$3-$4-$5');
}

const statsOf = (name) => at(world, 'stats', `${offlineUuid(name)}.json`);
const nameCache = at('usernamecache.json');

function cacheName(name, known) {
  const names = fs.existsSync(nameCache) ? JSON.parse(fs.readFileSync(nameCache, 'utf8')) : {};
  if (known) names[offlineUuid(name)] = name;
  else delete names[offlineUuid(name)];
  fs.writeFileSync(nameCache, JSON.stringify(names, null, 2));
}

/** What the players did in the other tests, or an earlier run, would count as time from before. */
function clearPlayTimes() {
  for (const name of ['BotA', 'BotB', 'BotC', ...PLAYING, ...AWAY, OLD, NAMELESS]) fs.rmSync(statsOf(name), { force: true });
  cacheName(OLD, false);
}

async function leaderboard() {
  console.log('-- who has played the longest');
  prepare();
  fs.appendFileSync(config, 'afk-minutes=1\n');
  clearPlayTimes();
  cacheName(OLD, true);
  fs.mkdirSync(at(world, 'stats'), { recursive: true });
  for (const name of [OLD, NAMELESS]) {
    // An hour, in ticks.
    fs.writeFileSync(statsOf(name), '{"stats":{"minecraft:custom":{"minecraft:play_time":72000}},"DataVersion":3955}');
  }

  await startServer();
  for (const name of [...PLAYING, ...AWAY]) await join(name);
  const token = await pair('Looker');
  const get = () => call(token, 'GET', '/api/v1/playtime');
  check('the play times need a token', (await call(null, 'GET', '/api/v1/playtime')).status === 401);
  await console_('execute at Crafter run setblock ~ ~1 ~2 minecraft:air\nexecute at Crafter run setblock ~ ~ ~2 minecraft:chest');
  const chest = bots.Crafter.findBlock({ matching: (block) => block.name === 'chest', maxDistance: 4 });
  const open = await bots.Crafter.openContainer(chest);
  // Everybody has been here for a minute then, and the two have not done anything since they came.
  for (let second = 0; second < 64; second++) {
    bots.Waver.swingArm('right');
    if (second % 3 === 0) bots.Looker.look(second, 0.2, true);
    if (second % 3 === 1) bots.Crafter.clickWindow(second % 9, 0, 0).catch(() => {});
    await sleep(1000);
  }

  const first = await get();
  // In all, as today may have begun a moment ago.
  const row = (answer, name) => answer.body.all?.find((r) => r.player.name === name);
  const playing = (r) => r?.afk === 0 && r.active >= 60;
  const away = (r) => r?.afk >= 60 && r.active <= 10;
  check('the chest was open all the time', bots.Crafter.currentWindow === open);
  check('who only turns their view is playing', playing(row(first, 'Looker')), first);
  check('who only uses a chest is playing', playing(row(first, 'Crafter')), first);
  check('who does nothing is away', away(row(first, 'Still')), first);
  check('who only waves is away', away(row(first, 'Waver')), first);
  const podium = first.body.podium?.map((r) => r.player.name) ?? [];
  check('the podium has three, those who play in front', podium.length === 3
    && podium.slice(0, 2).sort().join() === [...PLAYING].sort().join() && AWAY.includes(podium[2]), podium);

  // ---- what the game counted before the mod ----
  const old = row(first, OLD);
  check('somebody who has not been here since has only their time from before', old?.rank === 1
    && old.active === 0 && old.afk === 0 && old.before === 3600, old);
  check('that time is in no other list', ['podium', 'today', 'week', 'month'].every((list) => Array.isArray(first.body[list])
    && !first.body[list].some((r) => r.player.name === OLD)), first);
  check('nobody else has time from before', first.body.all?.filter((r) => 'before' in r).length === 1, first);
  check('a player without a name is not listed', first.status === 200 && !JSON.stringify(first.body).includes(offlineUuid(NAMELESS)), first);

  // ---- a ban ----
  await console_('execute at Crafter run setblock ~ ~ ~2 minecraft:air\nban Crafter');
  delete bots.Crafter;
  const banned = await get();
  check('a banned player is in no list, and nobody has their place', banned.status === 200
    && !JSON.stringify(banned.body).includes('Crafter')
    && banned.body.all.map((r) => r.rank).join() === '1,2,3,4', banned);
  await console_('pardon Crafter');
  const pardoned = await get();
  check('a pardoned player is back with their time', row(pardoned, 'Crafter')?.active >= row(first, 'Crafter')?.active, pardoned);

  // ---- a restart ----
  // The mod writes once a minute. Right after that, or if it came now, the stop would have nothing to save.
  const file = at('mainfo', 'playtime.json');
  await until(() => {
    const age = Date.now() - fs.statSync(file).mtimeMs;
    return age > 10000 && age < 45000;
  }, 'the last write to be a while ago', 40000);
  const last = await get();
  for (const name of Object.keys(bots)) delete bots[name];
  await stopServer();
  await startServer();
  const again = await get();
  const everybody = [...PLAYING, ...AWAY, OLD];
  const pairs = everybody.map((name) => [row(last, name), row(again, name)]);
  check('a restart loses no time', pairs.every(([a, b]) => a && b && b.active >= a.active && b.afk >= a.afk), pairs);
  // What passed from the question to the stop is new.
  check('and counts none a second time', again.body.all?.length <= everybody.length
    && pairs.every(([a, b]) => !b || a?.before === b.before && b.active + b.afk <= a.active + a.afk + 5), pairs);
  await stopServer();
}

// ---- quests ----

/** Asks again while the server still reads the quests, like the app. */
async function ask(token, route, lang = 'en', headers = {}) {
  return until(async () => {
    const answer = await call(token, 'GET', `/api/v1/quests${route}?lang=${lang}`, undefined, headers);
    return answer.status !== 503 && answer;
  }, `the quests${route}`, 30000);
}

const questsOf = (book) => book.chapters.flatMap((c) => c.quests);
const quest = (book, id) => questsOf(book).find((q) => q.id === id);
const inState = (state, id) => ['done', 'unclaimed', 'open'].filter((k) => state[k].includes(id)).join();

/** The state once it is as expected. The server keeps one for 10 seconds. */
async function stateWhen(token, test) {
  let last;
  await until(async () => {
    last = (await ask(token, '/state')).body;
    return test(last);
  }, 'the state', 25000).catch(() => {});
  return last;
}

/** Everything the server tells about quests, in both languages. */
async function told(token) {
  const all = [await ask(token, '/state')];
  for (const lang of ['en', 'zh-Hant']) {
    const book = await ask(token, '', lang);
    all.push(book);
    for (const { id } of book.body.chapters) all.push(await ask(token, `/chapter/${id}`, lang));
  }
  return JSON.stringify(all.map((r) => r.body));
}

async function quests() {
  if (!ftb) return;
  console.log('-- quests');
  prepare();
  await startServer();
  for (const name of ['BotA', 'BotB', 'BotC']) await join(name);
  const a = await pair('BotA');
  const b = await pair('BotB');
  const c = await pair('BotC');

  // ---- two teams: BotA with BotC, and BotB alone ----
  await say('BotA', '/ftbteams party create Miners');
  clear();
  await say('BotA', '/ftbteams party invite BotC');
  const invited = /\/ftbteams party join [^"\\]+/.exec(JSON.stringify(bots.BotC.seen.map((m) => m.json)))?.[0];
  check('BotC is invited to the team of BotA', Boolean(invited), bots.BotC.seen.map((m) => m.json));
  await say('BotC', invited);

  // ---- before anybody did anything ----
  for (const route of ['', '/state', `/chapter/${Q.START}`]) {
    check(`quests${route} needs a token`, (await call(null, 'GET', `/api/v1/quests${route}?lang=en`)).status === 401);
  }
  check('the pictures need a token', (await call(null, 'POST', '/api/v1/quests/icons', { icons: [] })).status === 401);

  const before = await ask(b, '');
  const book = before.body;
  check('the chapters are in the order of the game, those without a group first', before.status === 200
    && JSON.stringify(book.groups) === JSON.stringify([{ id: Q.GROUP, title: 'Machines' }])
    && JSON.stringify(book.chapters.map((x) => [x.id, x.title, x.group])) === JSON.stringify([
      [Q.START, 'Getting started', undefined], [Q.WORKSHOP, 'Workshop', Q.GROUP]]), book);
  const stone = quest(book, Q.STONE);
  check('a quest is where the game has it', stone?.title === 'Gather stone' && stone.x === 0 && stone.y === 0
    && stone.shape === 'gear' && stone.size === 2 && stone.needs.length === 0, stone);
  check('a quest shows what comes before it', quest(book, Q.LOOK)?.needs.join() === Q.STONE, quest(book, Q.LOOK));
  check('a chapter shows a quest of another one again', book.chapters[1]?.links?.map((l) => [l.quest, l.x].join()).join() === `${Q.STONE},-2`, book.chapters[1]);
  const chinese = (await ask(b, '', 'zh-Hant')).body;
  check('titles are in Chinese where the pack has them', quest(chinese, Q.STONE)?.title === '收集石頭'
    && quest(chinese, Q.LOOK)?.title === 'Look around' && chinese.chapters[0].title === '開始', chinese);

  const detail = (await ask(b, `/chapter/${Q.START}`)).body;
  const stoneText = detail.quests.find((q) => q.id === Q.STONE);
  check('a chapter says what to do and what it gives', stoneText?.tasks.length === 1 && stoneText.tasks[0].type === 'item'
    && stoneText.tasks[0].title === 'Cobblestone' && stoneText.tasks[0].max === 10
    && JSON.stringify(stoneText.rewards) === '[{"type":"xp","count":25}]', stoneText);
  check('the colors of the text are kept', stoneText?.text[0].runs.some((r) => r.t === 'ten' && r.c === 'gold'), stoneText?.text);

  // What is secret is in no answer, not even as what another quest needs.
  const hidden = [Q.BURIED, Q.NEVER, Q.ATTIC, Q.LOFT];
  for (const [name, token] of [['BotA', a], ['BotB', b], ['BotC', c]]) {
    const all = await told(token);
    check(`${name} is told nothing that is secret`, all.includes(Q.LAST) && !/secret|秘密/i.test(all) && !hidden.some((id) => all.includes(id)), all);
  }
  check('a quest leaves out the secret one it needs', quest(book, Q.LAST)?.needs.join() === Q.LOOK, quest(book, Q.LAST));
  const roofText = detail.quests.find((q) => q.id === Q.ROOF);
  check('a quest whose text shows once it is done says so', roofText?.hidden === 'text' && roofText.tasks.length === 2 && !roofText.text, roofText);
  const covered = (await ask(b, `/chapter/${Q.WORKSHOP}`)).body.quests[0];
  check('a covered quest says so', covered.id === Q.COVERED && covered.hidden === 'all' && !covered.text, covered);
  for (const id of [Q.ATTIC, '1B000000000000FF']) {
    const gone = await ask(b, `/chapter/${id}`);
    check(`chapter ${id} is not there for the player`, gone.status === 404 && gone.body.error === 'no_chapter', gone);
  }

  // ---- the picture, which comes from the mod itself ----
  const icon = await until(async () => quest((await ask(b, '')).body, Q.STONE).icon, 'the picture', 30000).catch(() => null);
  const pictures = await call(b, 'POST', '/api/v1/quests/icons', { icons: [icon ?? '', 'f'.repeat(32)] });
  const png = Buffer.from(pictures.body.icons?.[icon] ?? '', 'base64');
  check('the picture of a quest is a PNG file', pictures.status === 200 && png.subarray(1, 4).toString() === 'PNG', pictures);
  check('an unknown picture is left out', Object.keys(pictures.body.icons ?? {}).join() === icon, pictures);
  // Only now: the book changes when the pictures have been found.
  const { etag } = await ask(b, '');
  const same = await ask(b, '', 'en', { 'if-none-match': etag });
  check('an unchanged book is not sent again', Boolean(etag) && etag !== before.etag && same.status === 304, [before.etag, etag, same.status]);

  // ---- progress ----
  const fresh = await stateWhen(b, (s) => s.open.length === 1);
  check('at the start only the first quest is open', inState(fresh, Q.STONE) === 'open' && fresh.open.length === 1
    && fresh.done.length === 0 && fresh.half.length === 0, fresh);
  await console_('give BotA minecraft:cobblestone 4');
  const half = await stateWhen(a, (s) => s.half.length === 1);
  check('progress in the game reaches the phone', half.half[0]?.id === Q.STONE && half.half[0].tasks.join() === '4' && half.half[0].percent === 40, half);
  await console_('give BotA minecraft:cobblestone 6');
  const done = await stateWhen(a, (s) => s.done.length === 1);
  check('a finished quest is done, with its reward to take', inState(done, Q.STONE) === 'done,unclaimed' && done.half.length === 0
    && inState(done, Q.LOOK) === 'open' && inState(done, Q.BURIED) === 'open' && inState(done, Q.LAST) === '', done);
  const mate = await stateWhen(c, (s) => s.done.length === 1);
  check('the other player of the team sees the same', JSON.stringify(mate) === JSON.stringify(done), mate);
  const alone = await stateWhen(b, () => false);
  check('the other team sees nothing of it', JSON.stringify(alone) === JSON.stringify(fresh), alone);

  check('the book changed for the team only', done.book !== half.book && alone.book === fresh.book, [half.book, done.book, fresh.book, alone.book]);
  const opened = (await ask(a, '')).body;
  check('the buried quest is there now', quest(opened, Q.BURIED)?.title === 'Buried secret'
    && quest(opened, Q.LAST)?.needs.join() === `${Q.LOOK},${Q.BURIED}`, opened);
  const uncoveredStart = (await ask(a, `/chapter/${Q.START}`)).body;
  const uncovered = (await ask(a, `/chapter/${Q.WORKSHOP}`)).body.quests[0];
  check('the covered quest is readable now', !uncovered.hidden && uncovered.text[0].runs[0].t === 'The covered secret'
    && uncovered.optional === true && uncovered.repeat === true, uncovered);

  const events = matching(await history(b), 'quest');
  check('the finished quest is on the timeline once, with who did it', events.length === 1
    && events[0].text === 'Gather stone' && events[0].textZh === '收集石頭' && events[0].player?.name === 'BotA', events);
  // With two of the team online the server cannot tell who it was.
  await console_(`ftbquests change_progress BotA complete ${Q.LOOK}`);
  const both = await stateWhen(a, (s) => s.done.length === 2);
  const more = matching(await history(b), 'quest').filter((e) => e.text === 'Look around');
  check('a quest finished by a command is there once, without a name', both.done.includes(Q.LOOK) && more.length === 1 && !more[0].player, [both, more]);
  check('a quest without a Chinese title has only the English one', more[0] && !('textZh' in more[0]), more);

  // ---- what the game can keep from others is not announced ----
  await console_(`ftbquests change_progress BotB complete ${Q.NEVER}`);
  const found = await stateWhen(b, (s) => s.done.length === 1);
  check('a secret quest shows for the team that finished it', found.done.join() === Q.NEVER
    && quest((await ask(b, '')).body, Q.NEVER)?.title === 'Invisible secret', found);
  check('the other team still does not see it', !(await told(a)).includes(Q.NEVER));
  check('it is not on the timeline', matching(await history(a), 'quest').length === 2, matching(await history(a), 'quest'));

  // ---- a quest that FTB Quests tells of more than once ----
  // The quest is done with its first task. The extra one, finished within two seconds, looks like
  // a quest that a command completed. Both in one write, so that the time does not run out.
  await console_(`ftbquests change_progress BotA complete ${Q.ROOF_TASK}\nftbquests change_progress BotA complete ${Q.ROOF_EXTRA}`);
  // Here the whole quest is marked first, and each of its tasks looks like that.
  await console_(`ftbquests change_progress BotA complete ${Q.WALL}`);
  const built = await stateWhen(a, (s) => s.done.length === 4);
  const timeline = matching(await history(b), 'quest');
  // Doing what comes before it was not enough.
  const openRoof = uncoveredStart.quests.find((q) => q.id === Q.ROOF);
  check('its text is still hidden when it can be started', inState(done, Q.ROOF) === 'open' && openRoof?.hidden === 'text' && !openRoof.text, openRoof);
  const doneRoof = (await ask(a, `/chapter/${Q.START}`)).body.quests.find((q) => q.id === Q.ROOF);
  check('its text is there when it is done', !doneRoof?.hidden && doneRoof?.text[0].runs[0].t === 'It keeps the rain out.', doneRoof);
  for (const [id, title, how] of [[Q.ROOF, 'Build a roof', 'whose extra task is finished right after it'], [Q.WALL, 'Build a wall of stone', 'with an extra task, finished by a command,']]) {
    const seen = timeline.filter((e) => e.text === title);
    check(`a quest ${how} is on the timeline once`, built.done.includes(id) && seen.length === 1, [built.done, seen]);
  }

  // ---- the players are gone ----
  const answers = async (token) => ({ state: (await ask(token, '/state')).body, book: (await ask(token, '')).body });
  const online = { a: await answers(a), b: await answers(b) };
  const [idA, idC] = ['BotA', 'BotC'].map((n) => bots[n]._client.uuid);
  for (const name of Object.keys(bots)) await leave(name);
  // Longer than the server keeps a state.
  await sleep(11000);
  const offline = { a: await answers(a), b: await answers(b) };
  check('offline players see the same', JSON.stringify(offline) === JSON.stringify(online), offline);

  await stopServer();
  const party = fs.readdirSync(at(world, 'ftbteams', 'party')).map((n) => n.replace('.snbt', ''));
  check('there is one party', party.length === 1, party);
  Q.claim(serverDir, world, idA, Q.STONE_REWARD, party[0]);
  await startServer();
  const later = { a: await answers(a), b: await answers(b), c: await answers(c) };
  check('nobody has been in the game since the restart, and the progress is there', JSON.stringify(later.a.state.done) === JSON.stringify(online.a.state.done)
    && later.a.state.done.length === 4
    && JSON.stringify(later.b) === JSON.stringify(online.b), later);
  check('a reward is taken by one player and not by the other', later.a.state.unclaimed.length === 0
    && later.c.state.unclaimed.join() === Q.STONE, [idA, idC, later.a.state, later.c.state]);
  await stopServer();
}

try {
  prepare();
  await portTaken();
  await main();
  await mapAndNotifications();
  await apple();
  await widget();
  await leaderboard();
  await quests();

  // ---- what the server log may not contain ----
  const everything = allLogs + debugLogs;
  check('logs/debug.log was read', debugLogs.includes('Mainfo listens on'));
  for (const link of links) check('the pairing link is not in the server log', !everything.includes(link.split('/pair/')[1]));
  check('no token, cookie, key or address of Bark is in the server log', tokens.length === 12 + (fake ? 4 : 0) + (blueMap ? 1 : 0) + (ftb ? 3 : 0) && tokens.every((t) => !everything.includes(t)));
  const leaked = ['app-secret', 'game-secret', 'tell-secret', 'w-secret', 'to-everyone-selector', 'offline-secret',
    'unpaired-secret-1', 'unpaired-secret-2', 'for-the-new-owner', 'random-secret-', 'sorted-secret-',
    'cancel-command-secret', 'chance-secret-', 'typed-secret', 'later-secret',
    'quoted-secret-', 'push-secret'].filter((t) => everything.includes(t));
  check('no private message is in the server log', leaked.length === 0, leaked);
  const errors = allLogs.split('\n').filter((l) => /\/(ERROR|WARN)\] \[Mainfo\//.test(l) && !/Mainfo is off|Cannot start Mainfo|Cannot save that a device was removed|apns-key-file does not exist/.test(l));
  check('no other Mainfo errors or warnings are logged', errors.length === 0, errors.slice(0, 5));
} catch (e) {
  failures++;
  console.log('ERROR', e.stack);
} finally {
  for (const bot of Object.values(bots)) bot.quit();
  await stopServer();
  // Outside the repository, so that it cannot be committed.
  fs.writeFileSync(at('mainfo-e2e.log'), allLogs);
  for (const list of ['ops.json', 'whitelist.json', 'banned-players.json']) fs.writeFileSync(at(list), '[]\n');
  fs.rmSync(installed, { force: true });
  fs.rmSync(installedProbe, { force: true });
  fake?.close();
  for (const name of [appleKey, hosts, appleStore]) fs.rmSync(at(name), { force: true });
  fs.rmSync(datapack, { recursive: true, force: true });
  clearPlayTimes();
  fs.rmSync(at('mainfo', 'devices.json.tmp'), { recursive: true, force: true });
  console.log(failures ? `FAILED ${failures}` : 'ALL PASS');
  process.exit(failures ? 1 : 0);
}
