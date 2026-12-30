# Make a gateway

How to answer for your names from a blank project, with [Bun](https://bun.sh) and [ezccip](https://github.com/adraffy/ezccip.js).

`<resolver>` is the address of the contract your names use: `ContextResolver` for ENS names, or `ContextDNSResolver` for DNS names ([deployments](../README.md#deployments)).

## 1. Create a project

```sh
mkdir my-gateway && cd my-gateway
bun init -y
bun add @adraffy/ezccip viem
```

## 2. Create a key

It signs every response. Anyone who has it can answer for your names, so don't commit `.env`.

```sh
bun -e 'import { generatePrivateKey } from "viem/accounts"; console.log(`GATEWAY_PRIVATE_KEY=${generatePrivateKey()}`)' >> .env
```

## 3. Write the gateway

Replace `index.ts`:

```ts
import { CCIPReadError, EZCCIP, ensProtocol, originFromQuery } from "@adraffy/ezccip";
import { serveEZCCIP } from "@adraffy/ezccip/serve";
import type { Hex } from "viem";

const ezccip = new EZCCIP({
    protocol: ensProtocol(process.env.GATEWAY_PRIVATE_KEY as Hex),
});

// your part: find the records of a name in a database, an API, ...
ezccip.enableENSIP10({
    async resolve(name) {
        if (name !== "raffy.eth") return; // the name doesn't exist
        return {
            text(key) {
                if (key === "description") return "hello from my gateway";
            },
            addr(coinType) {
                if (coinType === 60n) return "0x51050ec063d393217B436747617aD1C2285Aeeee";
            },
        };
    },
});

await serveEZCCIP(ezccip, {
    port: 8016,
    // sign for the resolver, which is in the URL. the sender is usually another contract
    parseOrigin(url) {
        const { origin, chainId } = originFromQuery(url);
        if (!origin) throw new CCIPReadError("add ?origin=<resolver> to the gateway url", { status: 400 });
        return { origin, chainId };
    },
});
```

```sh
bun index.ts
# Serving "ens" http://localhost:8016 signer=0xYourSigner
```

- Every record is optional: see [`ENSRecord`](https://github.com/adraffy/ezccip.js#processensip10) for the others
- Only the records that aren't onchain are asked for
- Subnames use the context of the name above them, so `resolve()` can also get `anything.raffy.eth`
- On Cloudflare Workers, Deno, etc. use [`createFetchHandler()`](https://github.com/adraffy/ezccip.js#createfetchhandler) instead of `serveEZCCIP()`, with the same `parseOrigin`

## 4. Use it for your name

Put the server online with HTTPS. Your **context** is the signer it printed, and its public URL with the resolver:

```
0xYourSigner https://gateway.example/?origin=<resolver>
```

**ENS name:** set `<resolver>` as the resolver, then set the context as the text record `ccip-context`:

```ts
import { type Address, parseAbi, toHex, type WalletClient } from "viem";
import { packetToBytes } from "viem/ens";

export function setContext(wallet: WalletClient, resolver: Address, name: string, context: string) {
    return wallet.writeContract({
        account: wallet.account!,
        chain: wallet.chain,
        address: resolver,
        abi: parseAbi(["function setText(bytes name, string key, string value)"]),
        functionName: "setText",
        args: [toHex(packetToBytes(name)), "ccip-context", context],
    });
}
```

**DNS name:** enable DNSSEC, then add a TXT record:

```
ENS1 <resolver> 0xYourSigner https://gateway.example/?origin=<resolver>
```

## 5. Try it

```ts
import { createPublicClient, http } from "viem";
import { mainnet } from "viem/chains";

const client = createPublicClient({ chain: mainnet, transport: http() });
console.log(await client.getEnsText({ name: "raffy.eth", key: "description", strict: true }));
```

| Problem | Why |
| --- | --- |
| `InvalidResponseSignature` | It's signed for another address than `<resolver>`, or with another key than the signer in the context |
| `add ?origin=<resolver>` | The URL in the context doesn't have it |
| `UnreachableName` | `resolve()` returned nothing for that name |
| Empty, and the gateway wasn't asked | The name doesn't use `<resolver>`, has no context, or is onchain-only |

## Without ezccip

Any language works. The server gets a [CCIP-Read](https://eips.ethereum.org/EIPS/eip-3668) request, where the calldata is
`resolve(bytes name, bytes data)`:

- `name` is DNS-encoded
- `data` is one call, eg. `text(node, key)`, or a `multicall(bytes[])` of them
- answer with the ABI-encoded result of that call, signed [like this](../README.md#context)
