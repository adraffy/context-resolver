import type { ENSRecord, ENSRecordProvider } from "@adraffy/ezccip";
import { type Hex, isHex } from "viem";
import { normalize } from "viem/ens";

/** Records of one name. Everything is optional. */
export type RecordData = {
	/** By coin type, eg. `"60"`. EVM coin types without a value use `"2147483648"` (ENSIP-19). */
	addr?: Record<string, Hex>;
	text?: Record<string, string>;
	data?: Record<string, Hex>;
	contenthash?: Hex;
	name?: string;
	pubkey?: { x: Hex; y: Hex };
};

/**
 * Records by normalized name.
 * `*.raffy.eth` answers every name below `raffy.eth` (any depth) without records of its own.
 */
export type RecordsFile = Record<string, RecordData>;

/** Serves records from a plain object. Throws if anything in it is malformed. */
export function createRecordProvider(file: RecordsFile): ENSRecordProvider {
	const records = new Map(Object.entries(file).map(([name, data]) => [checkName(name), toRecord(name, data)]));
	return (name) => {
		const exact = records.get(name);
		if (exact) return exact;
		for (let i = name.indexOf("."); i >= 0; i = name.indexOf(".", i + 1)) {
			const wildcard = records.get(`*${name.slice(i)}`);
			if (wildcard) return wildcard;
		}
		// undefined: UnreachableName
	};
}

function checkName(name: string): string {
	const base = name.startsWith("*.") ? name.slice(2) : name;
	if (!base || normalize(base) !== base) throw new TypeError(`name is not normalized: ${name}`);
	return name;
}

function toRecord(name: string, { addr = {}, text = {}, data = {}, contenthash, name: primary, pubkey }: RecordData) {
	const check = (key: string, value: Hex) => {
		if (!isHex(value) || value.length % 2) throw new TypeError(`${name}: ${key} is not hex: ${value}`);
		return value;
	};
	const addrs = new Map(Object.entries(addr).map(([k, v]) => [BigInt(k), check(`addr ${k}`, v)]));
	const texts = new Map(Object.entries(text));
	const datas = new Map(Object.entries(data).map(([k, v]) => [k, check(`data ${k}`, v)]));
	if (contenthash) check("contenthash", contenthash);
	return {
		addr: (coinType) => addrs.get(coinType),
		text: (key) => texts.get(key),
		data: (key) => datas.get(key),
		contenthash: () => contenthash,
		name: () => primary,
		pubkey: () => pubkey,
	} satisfies ENSRecord;
}
