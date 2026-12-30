import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import type { EZCCIPServer } from "@adraffy/ezccip/serve";
import { p256 } from "@noble/curves/p256";
import {
	type Address,
	concat,
	decodeFunctionResult,
	encodeAbiParameters,
	encodeFunctionData,
	type Hex,
	parseAbi,
	toHex,
	zeroAddress,
} from "viem";
import { generatePrivateKey, privateKeyToAccount } from "viem/accounts";
import { formatContext, gatewayURL } from "../src/context.js";
import { serveGateway } from "../src/gateway.js";
import { createNamespaceProvider } from "../src/records.js";
import { dnsEncode, profiles, startChain, text } from "./fixture.js";

const registryAbi = parseAbi(["function set(string label, address owner, address resolver, address subregistry)"]);

const resolverAbi = parseAbi([
	"function resolve(bytes name, bytes data) view returns (bytes)",
	"function setText(bytes name, string key, string value)",
	"function setRecordOnchainOnly(bytes name, bytes data, bool onchainOnly)",
	"error OffchainLookup(address sender, string[] urls, bytes callData, bytes4 callbackFunction, bytes extraData)",
	"error InvalidResponseSignature(bytes signer)",
	"error UnreachableName(bytes name)",
]);

const dnsResolverAbi = parseAbi([
	"function resolve(bytes name, bytes data, bytes context) view returns (bytes)",
	"error OffchainLookup(address sender, string[] urls, bytes callData, bytes4 callbackFunction, bytes extraData)",
]);

const relayAbi = parseAbi([
	"function resolve(address target, bytes name, bytes query, bytes context) view returns (bytes)",
	"error OffchainLookup(address sender, string[] urls, bytes callData, bytes4 callbackFunction, bytes extraData)",
]);

const NAME = "raffy.eth";

const account = privateKeyToAccount(generatePrivateKey()); // signs for the gateway

type Deployed<abi> = { address: Address; abi: abi };

let chain: Awaited<ReturnType<typeof startChain>>;
let gateway: EZCCIPServer;
let resolver: Deployed<typeof resolverAbi>;
let dnsResolver: Deployed<typeof dnsResolverAbi>;
const requests: string[] = []; // names and keys the gateway was asked for

const resolve = createNamespaceProvider({
	[NAME]: { text: { a: "offchain a", b: "offchain b", c: "offchain c" } },
	[`*.${NAME}`]: { text: { a: "offchain wildcard" } },
	"raffy.xyz": { text: { a: "offchain dns" } },
});

function signerContext(origin: Address, server = gateway, signer: Hex = account.address) {
	return formatContext({ signer, urls: [gatewayURL(server.endpoint, { origin })] });
}

const setText = (key: string, value: string, name = NAME) =>
	chain.write(resolver, "setText", [dnsEncode(name), key, value]);

const decodeText = (data: Hex) => decodeFunctionResult({ abi: profiles, functionName: "text", data });

async function getText(key: string, name = NAME) {
	return decodeText(
		await chain.client.readContract({ ...resolver, functionName: "resolve", args: [dnsEncode(name), text(key)] }),
	);
}

async function getTexts(keys: string[], name = NAME) {
	const data = encodeFunctionData({ abi: profiles, functionName: "multicall", args: [keys.map(text)] });
	const result = await chain.client.readContract({
		...resolver,
		functionName: "resolve",
		args: [dnsEncode(name), data],
	});
	return decodeFunctionResult({ abi: profiles, functionName: "multicall", data: result }).map(decodeText);
}

beforeAll(async () => {
	chain = await startChain();
	gateway = await serveGateway({
		signer: account,
		log: false,
		async resolve(name, ctx, history) {
			const record = await resolve(name, ctx, history);
			if (!record) return;
			return {
				...record,
				text(key) {
					requests.push(`${name}:${key}`);
					return record.text?.(key);
				},
			};
		},
	});
	const root = await chain.deploy("MockRegistry", registryAbi);
	const eth = await chain.deploy("MockRegistry", registryAbi);
	resolver = await chain.deploy("ContextResolver", resolverAbi, [root.address, chain.wallet.account.address]);
	dnsResolver = await chain.deploy("ContextDNSResolver", dnsResolverAbi, [chain.wallet.account.address]);
	await chain.write(root, "set", ["eth", zeroAddress, zeroAddress, eth.address]);
	await chain.write(eth, "set", ["raffy", chain.wallet.account.address, resolver.address, zeroAddress]);
	await setText("ccip-context", signerContext(resolver.address));
}, 60_000);

afterAll(async () => {
	chain?.stop();
	await gateway?.shutdown();
});

describe("ContextResolver", () => {
	test("offchain", async () => {
		expect(await getText("a")).toBe("offchain a");
		expect(await getText("missing")).toBe("");
	});

	test("offchain wildcard", async () => {
		expect(await getText("a", `x.y.${NAME}`)).toBe("offchain wildcard");
	});

	test("mixed multicall only asks for what is missing", async () => {
		await setText("b", "onchain b");
		requests.length = 0;
		expect(await getTexts(["a", "b", "c"])).toEqual(["offchain a", "onchain b", "offchain c"]);
		expect(requests.sort()).toEqual([`${NAME}:a`, `${NAME}:c`]);

		requests.length = 0;
		expect(await getTexts(["b", "b"])).toEqual(["onchain b", "onchain b"]);
		expect(requests).toEqual([]);
		await setText("b", "");
		expect(await getText("b")).toBe("offchain b");
	});

	test("explicit null", async () => {
		await chain.write(resolver, "setRecordOnchainOnly", [dnsEncode(NAME), text("c"), true]);
		expect(await getText("c")).toBe("");
		expect(await getTexts(["c", "a"])).toEqual(["", "offchain a"]);
		await chain.write(resolver, "setRecordOnchainOnly", [dnsEncode(NAME), text("c"), false]);
	});

	test("unknown name", async () => {
		const name = "other.eth";
		expect(await getText("a", name)).toBe(""); // no context: nobody to ask
	});

	test("next url if one is down", async () => {
		const context = signerContext(resolver.address);
		const [signer, url] = context.split(" ");
		await setText("ccip-context", `${signer} http://127.0.0.1:1/ ${url}`);
		expect(await getText("a")).toBe("offchain a");
		await setText("ccip-context", context);
	});

	test("get instead of post", async () => {
		const context = signerContext(resolver.address);
		const url = gatewayURL(`${gateway.endpoint}/{sender}/{data}.json`, { origin: resolver.address });
		await setText("ccip-context", formatContext({ signer: account.address, urls: [url] }));
		expect(await getText("a")).toBe("offchain a");
		await setText("ccip-context", context);
	});

	test("wrong signer", async () => {
		await setText("ccip-context", signerContext(resolver.address, gateway, zeroAddress));
		await expect(getText("a")).rejects.toThrow("InvalidResponseSignature");
		await setText("ccip-context", signerContext(resolver.address));
	});

	test("url without origin", async () => {
		await setText("ccip-context", formatContext({ signer: account.address, urls: [gateway.endpoint] }));
		await expect(getText("a")).rejects.toThrow("add ?origin=");
		await setText("ccip-context", signerContext(resolver.address));
	});

	test("ERC-7913 signer: P-256 key", async () => {
		const verifier = await chain.deploy("P256Verifier", [], [], "MockSigners");
		const key = p256.utils.randomPrivateKey();
		const server = await serveGateway({
			signer: {
				address: verifier.address, // only for logs
				sign: async ({ hash }) => toHex(p256.sign(hash.slice(2), key).toCompactRawBytes()),
			},
			resolve,
			log: false,
		});
		const signer = concat([verifier.address, toHex(p256.getPublicKey(key, false).slice(1))]);
		await setText("ccip-context", signerContext(resolver.address, server, signer));
		expect(await getTexts(["a", "b"])).toEqual(["offchain a", "offchain b"]);
		await setText("ccip-context", signerContext(resolver.address));
		await server.shutdown();
	});
});

describe("ContextDNSResolver", () => {
	const name = "raffy.xyz";
	const context = () => toHex(signerContext(dnsResolver.address));

	test("offchain", async () => {
		const result = await chain.client.readContract({
			...dnsResolver,
			functionName: "resolve",
			args: [dnsEncode(name), text("a"), context()],
		});
		expect(decodeText(result)).toBe("offchain dns");
	});

	test("ccip-context isn't asked from the gateway", async () => {
		const resolveDNS = (data: Hex) =>
			chain.client.readContract({
				...dnsResolver,
				functionName: "resolve",
				args: [dnsEncode(name), data, context()],
			});
		const expected = signerContext(dnsResolver.address);
		requests.length = 0;
		expect(decodeText(await resolveDNS(text("ccip-context")))).toBe(expected);
		expect(requests).toEqual([]);
		const data = encodeFunctionData({
			abi: profiles,
			functionName: "multicall",
			args: [["a", "ccip-context", "a"].map(text)],
		});
		const answers = decodeFunctionResult({
			abi: profiles,
			functionName: "multicall",
			data: await resolveDNS(data),
		});
		expect(answers.map(decodeText)).toEqual(["offchain dns", expected, "offchain dns"]);
		expect(requests).toEqual([`${name}:a`, `${name}:a`]);
	});

	// the gateway sees the relay as the sender
	test("through ENSv1 OffchainDNSResolver", async () => {
		const relay = await chain.deploy("MockOffchainDNSResolver", relayAbi);
		const result = await chain.client.readContract({
			...relay,
			functionName: "resolve",
			args: [dnsResolver.address, dnsEncode(name), text("a"), context()],
		});
		expect(result).toBe(encodeAbiParameters([{ type: "string" }], ["offchain dns"]));
	});
});
