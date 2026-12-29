import { describe, expect, test } from "bun:test";
import { formatContext, gatewayURL, parseContext } from "../src/context.js";

const signer = "0x51050ec063d393217B436747617aD1C2285Aeeee";

describe("context", () => {
	test("roundtrip", () => {
		const context = { signer, urls: ["https://a/", "https://b/{sender}/{data}"] } as const;
		const formatted = formatContext({ ...context, urls: [...context.urls] });
		expect(formatted).toBe(`${signer} https://a/ https://b/{sender}/{data}`);
		expect(parseContext(formatted)).toEqual({ ...context, urls: [...context.urls] });
	});
	test("erc-7913 key", () => {
		expect(parseContext(`${signer}1234 https://a`).signer).toBe(`${signer}1234`);
	});
	test("invalid", () => {
		expect(() => parseContext("")).toThrow("invalid signer");
		expect(() => parseContext("https://a")).toThrow("invalid signer");
		expect(() => parseContext(`${signer.slice(0, -2)} https://a`)).toThrow("invalid signer");
		expect(() => parseContext(`${signer}1 https://a`)).toThrow("invalid signer");
		expect(() => parseContext(signer)).toThrow("expected a url");
		expect(() => formatContext({ signer, urls: ["https://a b"] })).toThrow("invalid url");
	});
	test("gatewayURL", () => {
		expect(gatewayURL("https://a/x?y=1", { origin: signer, chainId: 1 })).toBe(
			`https://a/x?y=1&origin=${signer}&chainId=1`,
		);
		expect(gatewayURL("https://a/{sender}/{data}", { origin: signer })).toBe(
			`https://a/{sender}/{data}?origin=${signer}`,
		);
	});
});
