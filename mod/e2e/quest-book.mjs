// A small book for FTB Quests with everything the phone must and must not see. What a player who
// has not started may not see has "secret" or 秘密 in its text.
import fs from 'node:fs';
import path from 'node:path';

export const GROUP = '1A00000000000001';
export const START = '1B00000000000001';
export const WORKSHOP = '1B00000000000002';
export const ATTIC = '1B00000000000003';
export const STONE = '1C00000000000001';
export const LOOK = '1C00000000000002';
export const BURIED = '1C00000000000003';
export const LAST = '1C00000000000004';
export const NEVER = '1C00000000000005';
export const COVERED = '1C00000000000006';
export const LOFT = '1C00000000000007';
export const ROOF = '1C00000000000008';
export const WALL = '1C00000000000009';
export const ROOF_TASK = '1E00000000000008';
export const ROOF_EXTRA = '1E00000000000009';
export const LINK = '1D00000000000001';
export const STONE_REWARD = '1F00000000000001';

/**
 * What FTB sends to a player who does not edit the quests: `registerS2C` in its classes for the
 * network. NeoForge refuses to send one that the player has not named. At the login that throws
 * the player out, later it stops the server.
 */
export const CHANNELS = [
  ...['claim_reward_response', 'clear_display_cache', 'create_other_team_data', 'custom_toast', 'notify_completion',
    'notify_item_reward', 'notify_reward', 'object_completed', 'object_completed_reset', 'object_started', 'object_started_reset',
    'open_quest_book', 'reset_reward', 'sync_editing_mode', 'sync_editor_permission', 'sync_lock', 'sync_quests',
    'sync_reward_blocking', 'sync_team_data', 'team_data_changed', 'toggle_pinned_response', 'update_task_progress',
    'update_team_data'].map((n) => `ftbquests:${n}_message`),
  'ftbquests:sync_translation_table', 'ftbquests:sync_translation_to_client', 'ftbquests:clear_repeat_cooldown',
  ...['send_message_response', 'sync_msg_history', 'sync_teams', 'toggle_chat_response', 'update_presence',
    'update_properties_response', 'open_gui', 'open_my_team_gui'].map((n) => `ftbteams:${n}`),
  'ftblibrary:sidebar_button_visibility', 'ftblibrary:sync_config_from_server_packet', 'ftblibrary:sync_game_stage',
  'ftblibrary:sync_known_server_registries',
];

const check = (id) => `tasks: [{ id: "${id}", type: "checkmark" }]`;

/** The quest is done with the first one. The second can still be finished after it. */
const withExtra = (id, extra) => `tasks: [{ id: "${id}", type: "checkmark" }, { id: "${extra}", optional_task: true, type: "checkmark" }]`;

const files = {
  'data.snbt': `{
	default_quest_shape: "circle"
	detection_delay: 20
	progression_mode: "linear"
	version: 13
}`,
  'chapter_groups.snbt': `{ chapter_groups: [{ id: "${GROUP}" }] }`,
  'chapters/waypost_start.snbt': `{
	filename: "waypost_start"
	group: ""
	id: "${START}"
	order_index: 0
	quests: [
		{
			icon: { id: "ftbquests:book" }
			id: "${STONE}"
			rewards: [{ id: "${STONE_REWARD}", type: "xp", xp: 25 }]
			shape: "gear"
			size: 2.0d
			tasks: [{ count: 10L, id: "1E00000000000001", item: { count: 1, id: "minecraft:cobblestone" }, type: "item" }]
			x: 0.0d
			y: 0.0d
		}
		{
			dependencies: ["${STONE}"]
			id: "${LOOK}"
			${check('1E00000000000002')}
			x: 2.5d
			y: -1.5d
		}
		{
			dependencies: ["${STONE}"]
			hide_until_deps_complete: true
			id: "${BURIED}"
			${check('1E00000000000003')}
			x: 2.5d
			y: 1.5d
		}
		{
			dependencies: ["${LOOK}", "${BURIED}"]
			id: "${LAST}"
			${check('1E00000000000004')}
			x: 5.0d
			y: 0.0d
		}
		{
			id: "${NEVER}"
			invisible: true
			${check('1E00000000000005')}
			x: 0.0d
			y: 4.0d
		}
		{
			dependencies: ["${STONE}"]
			hide_text_until_complete: true
			id: "${ROOF}"
			${withExtra(ROOF_TASK, ROOF_EXTRA)}
			x: 2.5d
			y: 4.0d
		}
		{
			dependencies: ["${STONE}"]
			id: "${WALL}"
			${withExtra('1E0000000000000A', '1E0000000000000B')}
			x: 5.0d
			y: 4.0d
		}
	]
}`,
  'chapters/waypost_workshop.snbt': `{
	filename: "waypost_workshop"
	group: "${GROUP}"
	id: "${WORKSHOP}"
	order_index: 0
	quest_links: [{ id: "${LINK}", linked_quest: "${STONE}", x: -2.0d, y: 0.0d }]
	quests: [{
		can_repeat: true
		dependencies: ["${STONE}"]
		hide_details_until_startable: true
		id: "${COVERED}"
		optional: true
		${check('1E00000000000006')}
		x: 0.0d
		y: 0.0d
	}]
}`,
  'chapters/waypost_attic.snbt': `{
	always_invisible: true
	filename: "waypost_attic"
	group: "${GROUP}"
	id: "${ATTIC}"
	order_index: 1
	quests: [{
		id: "${LOFT}"
		${check('1E00000000000007')}
		x: 0.0d
		y: 0.0d
	}]
}`,
  'lang/en_us.snbt': `{
	chapter.${START}.title: "Getting started"
	chapter.${WORKSHOP}.title: "Workshop"
	chapter.${ATTIC}.title: "Attic secret"
	chapter_group.${GROUP}.title: "Machines"
	quest.${STONE}.title: "Gather stone"
	quest.${STONE}.quest_desc: ["Dig &6ten&r stones."]
	quest.${LOOK}.title: "Look around"
	quest.${BURIED}.title: "Buried secret"
	quest.${LAST}.title: "The last one"
	quest.${NEVER}.title: "Invisible secret"
	quest.${ROOF}.title: "Build a roof"
	quest.${ROOF}.quest_desc: ["It keeps the rain out."]
	quest.${WALL}.title: "&bBuild a &#27AEB9wall of stone"
	quest.${COVERED}.title: "Covered"
	quest.${COVERED}.quest_desc: ["The covered secret"]
	quest.${LOFT}.title: "Loft secret"
}`,
  // The other titles have no translation, so the phone gets the English ones.
  'lang/zh_tw.snbt': `{
	chapter.${START}.title: "開始"
	quest.${STONE}.title: "收集石頭"
	quest.${BURIED}.title: "埋起來的秘密"
}`,
};

/** Writes the book and forgets all progress and teams. Refuses to replace a book of somebody. */
export function installBook(serverDir, world) {
  const book = path.join(serverDir, 'config', 'ftbquests', 'quests');
  const theirs = ['chapters', 'reward_tables'].map((n) => path.join(book, n))
    .flatMap((folder) => (fs.existsSync(folder) ? fs.readdirSync(folder) : [])).filter((n) => !n.startsWith('waypost_'));
  if (theirs.length) throw new Error(`Refusing to replace the quests in ${book}: ${theirs.slice(0, 3).join(', ')}`);
  fs.rmSync(book, { recursive: true, force: true });
  for (const [name, text] of Object.entries(files)) {
    const file = path.join(book, name);
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, `${text}\n`);
  }
  for (const folder of ['ftbquests', 'ftbteams']) fs.rmSync(path.join(serverDir, world, folder), { recursive: true, force: true });
}

/** Writes down that a player took a reward, which only the client of the game can do. */
export function claim(serverDir, world, uuid, reward, team) {
  const file = path.join(serverDir, world, 'ftbquests', `${team}.snbt`);
  const text = fs.readFileSync(file, 'utf8');
  const claimed = text.replace(/claimed_rewards: \{\s*\}/, `claimed_rewards: {\n\t\t"${uuid.replaceAll('-', '')}:${reward}": 1783150403001L\n\t}`);
  if (claimed === text) throw new Error(`${file} has rewards already`);
  fs.writeFileSync(file, claimed);
}
