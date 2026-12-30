# Context Resolvers

An offchain resolver is usually deployed with one gateway and one signer. Here, each name brings its own:
a **context** says who signs and where to ask, so everybody can share the same two contracts.

| Contract | Context comes from | Onchain records |
| --- | --- | --- |
| [`ContextResolver`](contracts/src/ContextResolver.sol) | `ccip-context` text record | yes: onchain first, then the gateway |
| [`ContextDNSResolver`](contracts/src/ContextDNSResolver.sol) | DNSSEC TXT record: `ENS1 <resolver> <context>` | no |

Bring your own gateway: any CCIP-Read server that [signs for the resolver](#context) works.

- [**Make a gateway**](docs/gateway.md) from a blank project, with [ezccip](https://github.com/adraffy/ezccip.js)
- [`gateway/`](gateway) is a demo, and what the tests use

This is a new version of [TheOffchainResolver](https://etherscan.io/address/0x84c5AdB77dd9f362A1a3480009992d8d47325dc3#code) (TOR)
for ENSv2, based on [`SharedResolver`](https://github.com/ensdomains/contracts-v2/pull/421). Not audited.

### Deployments

| Contract | Mainnet |
| --- | --- |
| `ContextDNSResolver` | [`0x0000000000813c263D519178d7F575C6775952F1`](https://etherscan.io/address/0x0000000000813c263D519178d7F575C6775952F1#code) |
| `ContextResolver` | not yet |

This `ContextDNSResolver` is older than the code here: it asks the gateway for [`ccip-context`](#read-the-context-of-a-name) too.

## Context

```
<signer> <url> [<url>...]

0x51050ec063d393217B436747617aD1C2285Aeeee https://gateway.example
```

- `signer` is an [ERC-7913](https://eips.ethereum.org/EIPS/eip-7913) signer in hex: an address (EOA or ERC-1271), or `verifier || key`
- `url` is an [EIP-3668](https://eips.ethereum.org/EIPS/eip-3668) gateway; clients try them in order

> [!WARNING]
> **The gateway must sign for the `ContextResolver` or `ContextDNSResolver` that verifies the response, not for the `sender` of the request.**
>
> `sender` is the contract the client called. That's usually the UniversalResolver, which relays the lookup with its own
> address, so a response signed for `sender` reverts `InvalidResponseSignature`. The request doesn't include the resolver:
> the gateway has to know it, eg. from its settings or its URL.
>
> With [ezccip](https://github.com/adraffy/ezccip.js#sender-vs-origin), put it in the URL: `https://gateway.example/?origin=<resolver>`

Responses use the "ens" format of [offchain-resolver](https://github.com/ensdomains/offchain-resolver) and
[ezccip](https://github.com/adraffy/ezccip.js):

- hash: `keccak256(0x1900 || resolver || expires || keccak256(request) || keccak256(result))`
- response: `abi.encode(bytes result, uint64 expires, bytes signature)`

The contracts check that the given signer signed, instead of recovering who did.

### Read the context of a name

For debugging, resolve the text record `ccip-context`. With both contracts, it's the context in use for that name, or
empty if there is none. It never comes from the gateway, so it also works if the gateway is down.

Another resolver may answer anything for that key. To be sure, check the [ERC-7996](https://eips.ethereum.org/EIPS/eip-7996) feature first:

```solidity
resolver.supportsFeature(0xfffa5fed) // bytes4(keccak256("eth.ens.resolver.ccip-context"))
```

- ENS name: `resolver` is what `findResolver(name)` of the UniversalResolver returns
- DNS name: that returns the DNS resolver of ENS, so call `getResolver(name)` on it to get `resolver`. This needs CCIP-Read, for the TXT record

For an inherited context, `findContext(name)` of `ContextResolver` also says which name has it.

## ContextResolver

Setters, approvals, and ownership are the same as `SharedResolver`. Without a context, so is everything else.

> [!NOTE]
> Like the `PublicResolver`, existing records stay when a name gets a new owner. New owners should call `clear(name)` first.
> It removes everything set for that name, including `ccip-context`: otherwise, the gateway of the previous owner still
> answers for missing records. Subnames have their own records, and are cleared separately.

### How a record is resolved

| Onchain value | Onchain-only | Context | Answer |
| --- | --- | --- | --- |
| set | | | the onchain value |
| empty | ✅ | | null |
| empty | ❌ | ❌ | null |
| empty | ❌ | ✅ | from the gateway |

- A cleared value is the same as no value, so **explicit null** is a separate setting:
  - one record: `setRecordOnchainOnly(name, text(0, "avatar"), true)`
  - the whole name: `setOnchainOnly(name, true)`
- An onchain default address (ENSIP-19) counts as a value for every EVM coin type: it's used before asking the gateway for that coin type.
  `hasAddr()` isn't asked either: like in `SharedResolver`, it's `false` for a coin type that only has the default
- Profiles the contract doesn't know are asked from the gateway
- `resolve(multicall)` only asks the gateway for the missing records and puts the answers in place. If nothing is missing, there is no lookup
- `addr(node)` and `addr(node, coinType)` can be called directly, but only answer from onchain records: a gateway needs the name, not the node
- `ccip-context` is never asked from the gateway: it's [the context in use](#read-the-context-of-a-name), even if it's inherited
- `resolveOnchain(name, data)` shows what is onchain, and if `resolve()` would ask the gateway

### Which context is used

The nearest one: from the name itself, then up through the names above it.

- Only from names that use this resolver now (in the ENSv2 registries, including by wildcard). What a name left behind is ignored after it changes its resolver, but not after it only changes its owner
- The owner doesn't matter: if `bob.raffy.eth` uses this resolver without a context, the gateway of `raffy.eth` answers for what is missing
- So whoever can set the context of a name also answers for the names below it. That includes an operator who is only approved for that name, and their context stays after the approval is removed
- `setOnchainOnly(name, true)` opts out: for the name, and for names below it unless a context is set there or at the name

### Callback

`resolveCallback()` reads the records and the context again, and only takes the question from `extraData`.
Its answer is always onchain, or signed by the current signer. If the records change in between, the request is
different and it reverts `InvalidResponseSignature`: try again.

`ContextDNSResolver` has nothing onchain to check, so its callback trusts the signer in `extraData`.

## Primary name

Both contracts are `Ownable`, so they can have a primary name. That's all the owner can do: names and records only
belong to the owners in the ENS registries.

- The name also has to resolve to the contract
- On Ethereum, use `setNameForAddr()` of the ENSv1 [`ReverseRegistrar`](https://etherscan.io/address/0xa58E81fe9b61B5c3fE2AFD33CF304c454AbFc7Cb), or the ENSv2 adapters
- After it's named, the owner can call `renounceOwnership()`: the name stays

## Limitations

- If the gateway is down, a multicall that needs it fails, including the records that are onchain
- The signature doesn't include the chain. If a resolver has the same address on two chains, use a different signer on each
- An ENSv1 `OffchainDNSResolver` only reads the first 255 bytes of a TXT record

## Differences from TOR

- The text record is `ccip-context` instead of `ccip.context`, to follow [ENSIP-5](https://docs.ens.domains/ensip/5): a key with a dot is for a service
- ENSv2 registries, name-based setters
- "ens" signatures, ERC-7913 signers, many URLs
- Explicit null for one record
- No context resolves to null, instead of reverting `Unreachable`
- The gateway is asked for the missing records, instead of all of them
- DNS is a separate contract without records
- Removed: the fallback resolver (`_.name`), the onchain/offchain prefixes, `pubkey()`, TinyKV

Unlike `SharedResolver`, the contracts are `Ownable` instead of `DelegatedContractNamer`.

## Development

Requires [Foundry](https://getfoundry.sh) and [Bun](https://bun.sh).

```sh
(cd contracts && forge i) # ens-std, and forge-std for tests
(cd contracts && forge test)
(cd gateway && bun install && bun test) # end to end, uses anvil
(cd contracts && FOUNDRY_PROFILE=fork forge test) # with the ENSv2 contracts on mainnet
```

`contracts/test/SharedResolverParity.t.sol` is the test suite of `SharedResolver`, run against `ContextResolver`.

The fork tests use a public archive node, or `MAINNET_RPC_URL` if set.

Run the demo gateway:

```sh
cd gateway
cp .env.example .env # add GATEWAY_PRIVATE_KEY
bun start            # prints the signer
```

- the [context](#context) is that signer and the public URL of your gateway
- it uses ezccip, so the URL needs `?origin=<resolver>`: requests without it are rejected
- for another source, or a signer that isn't a private key, use [`serveGateway()`](gateway/src/gateway.ts)

### Records of the demo gateway

`RECORDS` is a module with records by name, eg. [`namespace.ts`](gateway/namespace.ts). `*.raffy.eth` answers any name
below `raffy.eth` without its own. A name, a profile, or a single record can be a value or a function:

```ts
export default {
    "raffy.eth": {
        addr: { 60: "0x51050ec063d393217B436747617aD1C2285Aeeee" },
        text: {
            description: "p ^ ~p",
            location: () => new Date().toLocaleString(), // only runs when it's asked for
        },
    },
    "*.nft.raffy.eth": async ({ sub }) => { // chonk.nft.raffy.eth => "chonk"
        const nft = await fetchNFT(sub);
        if (nft) return { text: { avatar: nft.image } }; // otherwise, the name doesn't exist
    },
    "*.raffy.eth": { text: (key, { name }) => `${key} of ${name}` },
} satisfies Namespace;
```

It reloads when the file changes, or one of its relative imports does. If there is something wrong with the new version,
the gateway logs why and keeps using the last one.

For your own records, copy `namespace.ts` to `namespace.local.ts`, and set `RECORDS=namespace.local.ts` in `.env`.
Git ignores both files, so you can still pull updates.

### Try the demo with a DNS name

`ContextDNSResolver` is already deployed, so all you need is a DNS name with DNSSEC, and a public URL for the gateway.

1. Create `namespace.local.ts` as above, and add your name to it:

    ```ts
    "example.com": { text: { description: "hello from my gateway" } },
    ```

2. Run `bun start`, and make it available at a public URL, eg. `https://gateway.example`. It prints the signer.

3. Add a TXT record to `example.com`, with your signer and URL. The resolver is there twice: ENS needs it, and so does the gateway.

    ```
    ENS1 0x0000000000813c263D519178d7F575C6775952F1 <signer> https://gateway.example/?origin=0x0000000000813c263D519178d7F575C6775952F1
    ```

4. [Resolve](docs/gateway.md#5-try-it) the `description` of `example.com`. That page also explains the usual errors.

### Dependencies

- [ens-std](https://github.com/ensdomains/ens-std): ENS interfaces and libraries, as a submodule. It's still changing, so it's pinned to a commit.
  To update: `cd contracts && forge i ensdomains/ens-std@<commit>` with the full hash, then run the tests and commit.
  `forge update` doesn't work here: in a subfolder, it expects other paths in `foundry.lock` than `forge i` writes
- `contracts/src/vendor/openzeppelin` has copies of `Ownable`, `Context`, and two interfaces: ERC-1271 and ERC-7913. The first line of each file has its source

## License

[MIT](LICENSE). The vendored OpenZeppelin files are MIT too.
