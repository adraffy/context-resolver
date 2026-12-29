import { type Address, getAddress, type Hex, isHex, size } from "viem";
import { formatContext, gatewayURL } from "./context.js";
import { createFileProvider } from "./file.js";
import { serveGateway } from "./gateway.js";

const {
	GATEWAY_PRIVATE_KEY,
	RECORDS = "records.json",
	PORT = "8016",
	PUBLIC_URL,
	RESOLVERS = "",
	CHAIN_ID,
} = process.env;

if (!isHex(GATEWAY_PRIVATE_KEY) || size(GATEWAY_PRIVATE_KEY) !== 32) {
	console.error("GATEWAY_PRIVATE_KEY must be a 32-byte hex private key (see .env.example)");
	process.exit(1);
}

const { resolve } = await createFileProvider(RECORDS);
const gateway = await serveGateway({
	signer: GATEWAY_PRIVATE_KEY as Hex,
	resolve,
	port: Number(PORT),
});

const signer = gateway.ezccip.protocol.signerAddress!;
for (const resolver of RESOLVERS.split(",").filter(Boolean)) {
	const origin = getAddress(resolver.trim() as Address);
	const url = gatewayURL(PUBLIC_URL ?? gateway.endpoint, { origin, ...(CHAIN_ID && { chainId: Number(CHAIN_ID) }) });
	console.log(`Context for ${origin}: ${formatContext({ signer, urls: [url] })}`);
}
