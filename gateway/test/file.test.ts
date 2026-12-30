import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { mkdtempSync, renameSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createFileProvider, type FileProvider } from "../src/file.js";

let dir: string;
let provider: FileProvider | undefined;
beforeEach(() => {
	dir = mkdtempSync(join(tmpdir(), "gateway-"));
});
afterEach(() => {
	provider?.stop();
	provider = undefined;
	rmSync(dir, { recursive: true });
});

/** Replaces the file, like editors do. */
function write(file: string, content: string) {
	writeFileSync(join(dir, "tmp"), content);
	renameSync(join(dir, "tmp"), join(dir, file));
}

/** Points `file` to another file, like Kubernetes does for config maps. */
function link(file: string, target: string) {
	symlinkSync(join(dir, target), join(dir, "tmp"));
	renameSync(join(dir, "tmp"), join(dir, file));
}

const open = (file: string) => createFileProvider(join(dir, file), { interval: 10, log: false });
const getText = async () => (await provider!.resolve("a.eth", undefined!, undefined!))?.text?.("k");

async function waitForText(expected: string) {
	const deadline = Date.now() + 3000;
	while ((await getText()) !== expected && Date.now() < deadline) await Bun.sleep(5);
	expect(await getText()).toBe(expected);
}

describe("module", () => {
	const module = (k: string) => `export default { "a.eth": { text: { k: (): string => ${k} } } };`;
	const MALFORMED = `export default { "a.eth": { text: { k: 1 } } };`;
	test("reload", async () => {
		write("a.ts", module(`"1"`));
		provider = await open("a.ts");
		expect(await getText()).toBe("1");
		write("a.ts", module(`"2"`));
		await waitForText("2");
	});
	test("symlink", async () => {
		write("1.ts", module(`"1"`));
		write("2.ts", module(`"2"`));
		link("a.ts", "1.ts");
		provider = await open("a.ts");
		expect(await getText()).toBe("1");
		link("a.ts", "2.ts");
		await waitForText("2");
		write("2.ts", module(`"3"`));
		await waitForText("3");
	});
	test("reload an import", async () => {
		write("c.ts", `export const c = "1";`);
		write("b.ts", `export { c } from "./c.js";`);
		write("a.ts", `import { c } from "./b.js"; ${module("c")}`);
		provider = await open("a.ts");
		expect(await getText()).toBe("1");
		write("c.ts", "export const c = ;");
		await Bun.sleep(100);
		expect(await getText()).toBe("1");
		write("c.ts", `export const c = "2";`);
		await waitForText("2");
	});
	test("reload an imported json file", async () => {
		const json = (k: string) => JSON.stringify({ "a.eth": { text: { k } } });
		write("a.json", json("1"));
		write("a.ts", `import records from "./a.json" with { type: "json" }; export default records;`);
		provider = await open("a.ts");
		expect(await getText()).toBe("1");
		write("a.json", "{");
		await Bun.sleep(100);
		expect(await getText()).toBe("1");
		write("a.json", json("2"));
		await waitForText("2");
	});
	test("keeps the last version until it's fixed", async () => {
		write("a.ts", module(`"1"`));
		provider = await open("a.ts");
		for (const broken of ["export default {", "export const a = 1;", `throw new Error("oops");`, MALFORMED]) {
			write("a.ts", broken);
			await Bun.sleep(100);
			expect(await getText()).toBe("1");
		}
		write("a.ts", module(`"fixed"`));
		await waitForText("fixed");
	});
	test("doesn't start with a broken file", async () => {
		write("a.ts", MALFORMED);
		await expect(open("a.ts")).rejects.toThrow("not a string");
		await expect(open("missing.ts")).rejects.toThrow();
	});
	test("stop", async () => {
		write("a.ts", module(`"1"`));
		provider = await open("a.ts");
		provider.stop();
		write("a.ts", module(`"2"`));
		await Bun.sleep(100);
		expect(await getText()).toBe("1");
	});
});
