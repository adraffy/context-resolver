import type { Namespace } from "./src/records.js";

// RECORDS=namespace.ts bun start
// edit this while it's running!

export default {
	"raffy.eth": {
		addr: { 60: "0x51050ec063d393217B436747617aD1C2285Aeeee" },
		text: {
			description: "p ^ ~p",
			// a function runs when that record is asked for
			location: () => new Date().toLocaleString("en-US", { timeZone: "America/Los_Angeles" }),
		},
	},

	"moo.raffy.eth": {
		text: {
			name: "Good Morning Cafe Moo #331",
			avatar: "https://gmcafe.s3.us-east-2.amazonaws.com/gmoo/original/331.png",
			url: "https://www.gmcafe.io/moo/331",
		},
	},

	// or, for the whole name: runs once per request
	"debug.raffy.eth": ({ name, ctx }) => ({
		text: { name, description: `${ctx.sender} asked for ${ctx.origin}`, location: new Date().toISOString() },
	}),

	// eg. adraffy.github.raffy.eth
	"*.github.raffy.eth": async ({ sub }) => {
		const res = await fetch(`https://api.github.com/users/${encodeURIComponent(sub)}`);
		if (res.status === 404) return; // the name doesn't exist
		if (!res.ok) throw new Error(`github: ${res.status}`);
		const user = (await res.json()) as Record<"name" | "bio" | "avatar_url" | "html_url", string | null>;
		return { text: { name: user.name, description: user.bio, avatar: user.avatar_url, url: user.html_url } };
	},

	// every key of a profile
	"*.raffy.eth": ({ sub }) => ({
		text: (key) => `"${key}" of "${sub}"`,
	}),
} satisfies Namespace;
