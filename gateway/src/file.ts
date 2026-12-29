import { readFileSync, realpathSync, unwatchFile, watchFile } from "node:fs";
import { dirname, resolve as resolvePath } from "node:path";
import type { ENSRecordProvider } from "@adraffy/ezccip";
import { createNamespaceProvider, createStaticProvider } from "./records.js";

export type FileProviderOptions = {
	/** How often to check for changes, in milliseconds. (default: 500) */
	interval?: number;
	/** (default: true) */
	log?: boolean;
};

export type FileProvider = {
	resolve: ENSRecordProvider;
	/** Stops checking for changes. */
	stop(): void;
};

/**
 * Serves the records of a file, and loads it again when it changes.
 * - `.json`: `StaticRecords`
 * - `.ts` or `.js`: a module that exports a `Namespace` as default. It also reloads if one of its relative imports changes
 *
 * Throws if it can't be loaded. If that happens after a change, it keeps the records from before until it's fixed.
 */
export async function createFileProvider(
	file: string,
	{ interval = 500, log = true }: FileProviderOptions = {},
): Promise<FileProvider> {
	const path = resolvePath(file);
	const isJSON = path.endsWith(".json");
	let files = new Set<string>();

	async function load(): Promise<ENSRecordProvider> {
		// watch first, so nothing is missed while loading
		const next = isJSON ? new Set([path]) : findModules(path);
		for (const x of next) if (!files.has(x)) watchFile(x, { interval, persistent: false }, reload);
		for (const x of files) if (!next.has(x)) unwatchFile(x, reload);
		files = next;
		if (isJSON) return createStaticProvider(await Bun.file(path).json());
		for (const x of files) delete require.cache[x]; // otherwise, import() returns the same module
		const { default: namespace } = await import(realpathSync(path)); // cached by real path
		if (!namespace || typeof namespace !== "object")
			throw new TypeError(`${file}: expected a namespace as default export`);
		return createNamespaceProvider(namespace);
	}

	let stopped = false;
	let queue = Promise.resolve();
	function reload() {
		queue = queue.then(async () => {
			if (stopped) return;
			try {
				provider = await load();
				if (log) console.log(`Reloaded ${file}`);
			} catch (err) {
				if (log) console.error(`Unable to reload ${file}, still using the last version:`, err);
			}
		});
	}

	function stop() {
		stopped = true;
		for (const x of files) unwatchFile(x, reload);
		files.clear();
	}

	let provider: ENSRecordProvider;
	try {
		provider = await load();
	} catch (err) {
		stop();
		throw err;
	}
	return { resolve: (...args) => provider(...args), stop };
}

const transpiler = new Bun.Transpiler({ loader: "ts" });

/** The module, and everything it imports by relative path. Includes the real paths of symlinks. */
function findModules(path: string): Set<string> {
	const files = new Set([path]);
	// also visits what is added on the way
	for (const file of files) {
		try {
			const real = realpathSync(file);
			files.add(real);
			for (const x of transpiler.scanImports(readFileSync(real, "utf8"))) {
				if (x.path.startsWith(".")) files.add(Bun.resolveSync(x.path, dirname(real)));
			}
		} catch {
			// not a module, or broken: import() says why
		}
	}
	return files;
}
