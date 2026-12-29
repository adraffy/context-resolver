import {
	type Abi,
	type Address,
	createPublicClient,
	createWalletClient,
	encodeFunctionData,
	type Hex,
	http,
	parseAbi,
	toHex,
} from "viem";
import { mnemonicToAccount } from "viem/accounts";
import { foundry } from "viem/chains";
import { packetToBytes } from "viem/ens";

const CONTRACTS = new URL("../../contracts/", import.meta.url).pathname.replaceAll("%20", " ");

/** Record getters, for encoding what to resolve. */
export const profiles = parseAbi([
	"function addr(bytes32 node) view returns (address)",
	"function text(bytes32 node, string key) view returns (string)",
	"function contenthash(bytes32 node) view returns (bytes)",
	"function multicall(bytes[] calls) returns (bytes[])",
]);

export const NODE: Hex = `0x${"00".repeat(32)}`; // ignored by the resolvers

export const dnsEncode = (name: string) => toHex(packetToBytes(name));

export const text = (key: string) => encodeFunctionData({ abi: profiles, functionName: "text", args: [NODE, key] });

/** Builds the contracts and starts anvil on a random port. */
export async function startChain() {
	const build = Bun.spawnSync(["forge", "build"], { cwd: CONTRACTS });
	if (!build.success) throw new Error(build.stderr.toString());

	// osaka: has the P-256 precompile
	const anvil = Bun.spawn(["anvil", "--port", "0", "--hardfork", "osaka"], { stdout: "pipe", stderr: "inherit" });
	const reader = anvil.stdout.getReader();
	const decoder = new TextDecoder();
	let log = "";
	let port: string | undefined;
	while (!port) {
		const { value, done } = await reader.read();
		if (done) throw new Error(`anvil exited: ${log}`);
		log += decoder.decode(value);
		port = log.match(/Listening on [^\s]*:(\d+)/)?.[1];
	}
	(async () => {
		while (!(await reader.read()).done); // keep the pipe empty
	})();

	const transport = http(`http://127.0.0.1:${port}`);
	const client = createPublicClient({ chain: foundry, transport, cacheTime: 0 });
	const wallet = createWalletClient({
		chain: foundry,
		transport,
		account: mnemonicToAccount("test test test test test test test test test test test junk"), // anvil's default
	});

	async function send(hash: Promise<Hex>) {
		const receipt = await client.waitForTransactionReceipt({ hash: await hash, pollingInterval: 20 });
		if (receipt.status !== "success") throw new Error(`reverted: ${receipt.transactionHash}`);
		return receipt;
	}

	return {
		client,
		wallet,
		/** Deploys a contract by name, and returns what viem needs to call it. */
		async deploy<const abi extends Abi>(name: string, abi: abi, args: readonly unknown[] = [], file = name) {
			const artifact = await Bun.file(`${CONTRACTS}out/${file}.sol/${name}.json`).json();
			const { contractAddress } = await send(
				wallet.deployContract({ abi: artifact.abi, bytecode: artifact.bytecode.object, args }),
			);
			return { abi, address: contractAddress as Address };
		},
		async write(to: { address: Address; abi: Abi }, functionName: string, args: readonly unknown[]) {
			return send(wallet.writeContract({ ...to, functionName, args }));
		},
		stop: () => anvil.kill(),
	};
}
