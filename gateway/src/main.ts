import { type Hex, isHex, size } from "viem";
import { createFileProvider } from "./file.js";
import { serveGateway } from "./gateway.js";

const { GATEWAY_PRIVATE_KEY, RECORDS = "namespace.ts", PORT = "8016" } = process.env;

if (!isHex(GATEWAY_PRIVATE_KEY) || size(GATEWAY_PRIVATE_KEY) !== 32) {
	console.error("GATEWAY_PRIVATE_KEY must be a 32-byte hex private key (see .env.example)");
	process.exit(1);
}

const { resolve } = await createFileProvider(RECORDS);
await serveGateway({
	signer: GATEWAY_PRIVATE_KEY as Hex,
	resolve,
	port: Number(PORT),
});
