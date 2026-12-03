// Settings for web-ext, run from this directory. Pin the version in the
// command (see README.md) so lint and build results are reproducible.
export default {
	ignoreFiles: ["**/*.test.ts", "README.md", "web-ext-config.mjs"],
	build: {
		filename: "save-to-jester-{version}.zip",
		overwriteDest: true,
	},
};
