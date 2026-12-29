import { describe, expect, test } from "bun:test";
import type { ENSRecord, ENSRecordProvider, ReadContext } from "@adraffy/ezccip";
import namespace from "../namespace.js";
import { createNamespaceProvider, createStaticProvider } from "../src/records.js";

const ctx = { origin: "0x51050ec063d393217B436747617aD1C2285Aeeee" } as Partial<ReadContext> as ReadContext;

const getRecord = (resolve: ENSRecordProvider, name: string) => resolve(name, ctx, undefined!);
const getText = async (resolve: ENSRecordProvider, name: string, key = "k") =>
	(await getRecord(resolve, name))?.text?.(key);

describe("static", () => {
	test("exact, then nearest wildcard", async () => {
		const resolve = createStaticProvider({
			"a.eth": { text: { k: "a" } },
			"*.a.eth": { text: { k: "*.a" } },
			"*.b.a.eth": { text: { k: "*.b.a" } },
			"none.a.eth": null,
		});
		expect(await getText(resolve, "a.eth")).toBe("a");
		expect(await getText(resolve, "x.a.eth")).toBe("*.a");
		expect(await getText(resolve, "b.a.eth")).toBe("*.a");
		expect(await getText(resolve, "x.b.a.eth")).toBe("*.b.a");
		expect(await getRecord(resolve, "none.a.eth")).toBeUndefined();
		expect(await getRecord(resolve, "b.eth")).toBeUndefined();
	});
	test("malformed", () => {
		const create = (records: any) => () => createStaticProvider(records);
		expect(create({ "A.eth": {} })).toThrow("not normalized");
		expect(create({ "a.eth": "0x" })).toThrow("a.eth: records are not an object");
		expect(create({ "a.eth": { addr: { 60: "raffy.eth" } } })).toThrow("a.eth: addr 60 is not hex");
		expect(create({ "a.eth": { addr: { eth: "0x" } } })).toThrow("BigInt");
		expect(create({ "a.eth": { text: { k: 1 } } })).toThrow("a.eth: text k is not a string");
	});
});

describe("namespace", () => {
	test("only computes what is asked", async () => {
		const calls: string[] = [];
		const resolve = createNamespaceProvider({
			"a.eth": {
				text: {
					k: "static",
					now: async () => {
						calls.push("now");
						return "computed";
					},
				},
				contenthash: () => {
					calls.push("contenthash");
					return "0x1234";
				},
			},
		});
		expect(await getText(resolve, "a.eth")).toBe("static");
		expect(calls).toEqual([]);
		expect(await getText(resolve, "a.eth", "now")).toBe("computed");
		expect(calls).toEqual(["now"]);
		expect(await (await getRecord(resolve, "a.eth"))?.contenthash?.()).toBe("0x1234");
	});
	test("name", async () => {
		const resolve = createNamespaceProvider({
			"a.eth": ({ name, sub, ctx }) => ({ text: { k: `${name}|${sub}|${ctx.origin}` } }),
			"*.a.eth": async ({ name, sub }) => (sub === "no" ? undefined : { text: { k: `${name}|${sub}` } }),
		});
		expect(await getText(resolve, "a.eth")).toBe(`a.eth||${ctx.origin}`);
		expect(await getText(resolve, "x.y.a.eth")).toBe("x.y.a.eth|x.y");
		expect(await getText(resolve, "*.a.eth")).toBe("*.a.eth|*");
		expect(await getRecord(resolve, "no.a.eth")).toBeUndefined();
	});
	test("profile", async () => {
		const resolve = createNamespaceProvider({
			"*.a.eth": {
				text: (key, { sub }) => `${key} of ${sub}`,
				addr: (coinType) => (coinType === 60n ? new Uint8Array(20) : undefined),
			},
		});
		expect(await getText(resolve, "x.a.eth", "url")).toBe("url of x");
		const record = await getRecord(resolve, "x.a.eth");
		expect(await record?.addr?.(60n)).toEqual(new Uint8Array(20));
		expect(await record?.addr?.(0n)).toBeUndefined();
	});
	test("ENSRecord", async () => {
		class Custom implements ENSRecord {
			prefix = "custom";
			text(key: string) {
				return `${this.prefix} ${key}`;
			}
		}
		const resolve = createNamespaceProvider({ "a.eth": new Custom(), "b.eth": () => new Custom() });
		expect(await getText(resolve, "a.eth")).toBe("custom k");
		expect(await getText(resolve, "b.eth")).toBe("custom k");
	});
	test("malformed", async () => {
		const resolve = createNamespaceProvider({
			"a.eth": { text: { k: () => 1 as any } },
			"b.eth": () => ({ addr: { 60: "raffy.eth" as any } }),
		});
		expect(getText(resolve, "a.eth")).rejects.toThrow("a.eth: text k is not a string");
		expect(getText(resolve, "b.eth")).rejects.toThrow("b.eth: addr 60 is not hex");
	});
	test("example", async () => {
		const resolve = createNamespaceProvider(namespace);
		expect(await getText(resolve, "raffy.eth", "description")).toBe("p ^ ~p");
		expect(await getText(resolve, "raffy.eth", "location")).toMatch(/\d/);
		expect(await getText(resolve, "a.b.raffy.eth", "url")).toBe('"url" of "a.b"');
	});
});
