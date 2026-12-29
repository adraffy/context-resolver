import { type Address, getAddress, type Hex, isHex, size } from "viem";

/** Who signs, and where to ask: the `ccip-context` text record, or what follows the resolver in an "ENS1" TXT record. */
export type Context = {
	/** ERC-7913 signer: an address, or `verifier || key`. */
	signer: Hex;
	/** EIP-3668 gateway URLs. Clients try them in order. */
	urls: string[];
};

/** Formats `<signer> <url> [<url>...]`, and checks it like the contracts do (`LibContext`). */
export function formatContext({ signer, urls }: Context): string {
	if (!isHex(signer) || signer.length % 2 || size(signer) < 20) throw new TypeError(`invalid signer: ${signer}`);
	if (!urls.length) throw new TypeError("expected a url");
	for (const url of urls) {
		if (!url || url.includes(" ")) throw new TypeError(`invalid url: ${url}`);
	}
	return [size(signer) === 20 ? getAddress(signer) : signer, ...urls].join(" ");
}

/** Parses `<signer> <url> [<url>...]`. */
export function parseContext(context: string): Context {
	const [signer, ...urls] = context.split(" ").filter(Boolean);
	const parsed = { signer: signer as Hex, urls };
	formatContext(parsed); // validate
	return parsed;
}

/**
 * Adds the resolver to a gateway URL, as `?origin=0x...&chainId=1`.
 *
 * The signature is only valid for one resolver, and the request doesn't say which:
 * its `sender` is whoever relayed the lookup, eg. the UniversalResolver.
 */
export function gatewayURL(endpoint: string, { origin, chainId }: { origin: Address; chainId?: number }): string {
	const params = new URLSearchParams({ origin: getAddress(origin) });
	if (chainId !== undefined) params.set("chainId", String(chainId));
	// not `new URL()`: it would encode the EIP-3668 placeholders `{sender}` and `{data}`
	return `${endpoint}${endpoint.includes("?") ? "&" : "?"}${params}`;
}
