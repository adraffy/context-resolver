import type { BytesLike, ENSRecord, ENSRecordProvider, ReadContext } from "@adraffy/ezccip";
import { type Hex, isHex } from "viem";
import { normalize } from "viem/ens";

/** What the functions of a `Namespace` know about the request. */
export type RecordRequest = {
	/** The name, eg. `a.b.raffy.eth`. */
	name: string;
	/** What `*` stands for, eg. `a.b` at `*.raffy.eth`. Empty if it's not a wildcard. */
	sub: string;
	/** From ezccip, eg. `ctx.origin` is the resolver. */
	ctx: ReadContext;
};

type Maybe<T> = T | null | undefined;
type Compute<T, Args extends unknown[] = []> = (
	...args: [...Args, req: RecordRequest]
) => Maybe<T> | PromiseLike<Maybe<T>>;
type Value<T> = Maybe<T> | Compute<T>;
type Values<Key, T> = Record<string, Value<T>> | Compute<T, [key: Key]>;

/**
 * Records of one name. Everything is optional, and can be a function: it's only called if that record is asked for.
 *
 * An `ENSRecord` of ezccip works too.
 */
export type RecordData = {
	/** By coin type, eg. `60`. EVM coin types without a value use `2147483648` (ENSIP-19). */
	addr?: Values<bigint, BytesLike>;
	text?: Values<string, string>;
	data?: Values<string, BytesLike>;
	contenthash?: Value<BytesLike>;
	name?: Value<string>;
	pubkey?: Value<Pubkey | BytesLike>;
	ABI?: Compute<{ type: bigint; data: BytesLike } | BytesLike, [contentTypes: bigint]>;
};

type Pubkey = { x: bigint | Hex; y: bigint | Hex };

/**
 * Records by normalized name. A function is called once per request, and returns the records of the name.
 *
 * `*.raffy.eth` answers every name below `raffy.eth` (any depth) that isn't here.
 * Without records (`undefined` or `null`), the name doesn't exist.
 */
export type Namespace = Record<string, Value<RecordData>>;

/** The part of a `Namespace` that can be JSON. */
export type StaticRecords = Record<
	string,
	{
		addr?: Record<string, Hex>;
		text?: Record<string, string>;
		data?: Record<string, Hex>;
		contenthash?: Hex;
		name?: string;
		pubkey?: { x: Hex; y: Hex };
	} | null
>;

/** Serves records from plain JSON. Throws if anything in it is malformed. */
export function createStaticProvider(records: StaticRecords): ENSRecordProvider {
	return createNamespaceProvider(records);
}

/** Serves records from values and functions. Throws if any of the values are malformed. */
export function createNamespaceProvider(namespace: Namespace): ENSRecordProvider {
	const entries = new Map(Object.entries(namespace).map(([name, entry]) => [checkName(name), toEntry(name, entry)]));
	return (name, ctx) => {
		const exact = name.startsWith("*.") ? undefined : entries.get(name);
		if (exact) return exact({ name, sub: "", ctx });
		for (let i = name.indexOf("."); i >= 0; i = name.indexOf(".", i + 1)) {
			const wildcard = entries.get(`*${name.slice(i)}`);
			if (wildcard) return wildcard({ name, sub: name.slice(0, i), ctx });
		}
		// undefined: UnreachableName
	};
}

function checkName(name: string): string {
	const base = name.startsWith("*.") ? name.slice(2) : name;
	if (!base || normalize(base) !== base) throw new TypeError(`name is not normalized: ${name}`);
	return name;
}

type Entry = (req: RecordRequest) => Maybe<ENSRecord> | Promise<Maybe<ENSRecord>>;

function toEntry(name: string, entry: Value<RecordData>): Entry {
	if (typeof entry !== "function") return toRecord(name, entry);
	return async (req) => toRecord(name, await entry(req))(req);
}

type Check = { is: (value: unknown) => boolean; expected: string };

const BYTES: Check = {
	is: (value) => value instanceof Uint8Array || (isHex(value) && value.length % 2 === 0),
	expected: "hex",
};
const TEXT: Check = { is: (value) => typeof value === "string", expected: "a string" };
const OBJECT: Check = { is: (value) => typeof value === "object" || BYTES.is(value), expected: "an object" };

/** Checks the values now, and what the functions return when they're called. */
function toRecord(name: string, data: Maybe<RecordData>): (req: RecordRequest) => Maybe<ENSRecord> {
	if (data === undefined || data === null) return () => undefined;
	if (typeof data !== "object") throw new TypeError(`${name}: records are not an object: ${data}`);

	function check<T>(key: string, value: Maybe<T>, { is, expected }: Check): Maybe<T> {
		if (value === undefined || value === null || is(value)) return value;
		throw new TypeError(`${name}: ${key} is not ${expected}: ${value}`);
	}

	function one<T>(key: string, value: Value<T>, type: Check) {
		if (typeof value !== "function") {
			check(key, value, type);
			return () => value;
		}
		const compute = value as Compute<T>;
		return async (req: RecordRequest) => check(key, await compute.call(data, req), type);
	}

	function many<Key, T>(profile: string, values: Values<Key, T> = {}, type: Check, toKey: (key: string) => Key) {
		if (typeof values === "function") {
			return async (key: Key, req: RecordRequest) =>
				check(`${profile} ${key}`, await values.call(data, key, req), type);
		}
		const map = new Map(Object.entries(values).map(([k, v]) => [toKey(k), one(`${profile} ${k}`, v, type)]));
		return (key: Key, req: RecordRequest) => map.get(key)?.(req);
	}

	const addr = many("addr", data.addr, BYTES, BigInt);
	const text = many("text", data.text, TEXT, String);
	const datas = many("data", data.data, BYTES, String);
	const contenthash = one("contenthash", data.contenthash, BYTES);
	const primary = one("name", data.name, TEXT);
	const pubkey = one("pubkey", data.pubkey, OBJECT);
	return (req) => ({
		addr: (coinType) => addr(coinType, req),
		text: (key) => text(key, req),
		data: (key) => datas(key, req),
		contenthash: () => contenthash(req),
		name: () => primary(req),
		pubkey: () => pubkey(req),
		ABI: (contentTypes) => data.ABI?.(contentTypes, req),
	});
}
