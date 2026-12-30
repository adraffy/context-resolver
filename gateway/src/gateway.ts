import {
	CCIPReadError,
	type ENSRecordProvider,
	EZCCIP,
	ensProtocol,
	originFromQuery,
	type SignerLike,
	toSigner,
} from "@adraffy/ezccip";
import { type EZCCIPServer, serveEZCCIP } from "@adraffy/ezccip/serve";
import type { Address } from "viem";

export type GatewayOptions = {
	/**
	 * A private key, a viem `LocalAccount`, or `{ address, sign({ hash }) }`.
	 *
	 * For an ERC-7913 key, `sign()` returns the signature its verifier expects.
	 * `address` is only used for logs and `signerAddress`.
	 */
	signer: SignerLike;
	/** Finds the records of a name. */
	resolve: ENSRecordProvider;
	/** Response lifetime in seconds. (default: 60) */
	ttl?: number;
	/** (default: random open port) */
	port?: number;
	/** Interface to listen on. (default: all) */
	hostname?: string;
	/** (default: true) */
	log?: boolean;
};

export type Gateway = EZCCIPServer & {
	/**
	 * The signer to put in the context.
	 *
	 * For an ERC-7913 key, it's only the `address` from the options: the context needs `verifier || key`.
	 */
	readonly signerAddress: Address;
};

/** Starts a gateway for `ContextResolver` and `ContextDNSResolver`: signs with the "ens" protocol. */
export async function serveGateway(options: GatewayOptions): Promise<Gateway> {
	const { resolve, ttl, port, hostname, log } = options;
	const signer = toSigner(options.signer);
	const ezccip = new EZCCIP({ protocol: ensProtocol(signer), ttl }).enableENSIP10({ resolve });
	const server = await serveEZCCIP(ezccip, {
		...(port !== undefined && { port }),
		...(hostname !== undefined && { hostname }),
		...(log !== undefined && { log }),
		parseOrigin(url) {
			const { origin, chainId } = originFromQuery(url);
			// without this, the response is signed for the sender, and only fails onchain
			if (!origin) throw new CCIPReadError("add ?origin=<resolver> to the gateway url", { status: 400 });
			return { origin, chainId };
		},
	});
	return { ...server, signerAddress: signer.address };
}
