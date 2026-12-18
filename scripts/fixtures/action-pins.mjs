// The actions the workflows may use, each pinned to the commit of an exact
// release (resolved read-only: gh api repos/<o>/<r>/git/ref/tags/<tag>, an
// annotated tag dereferenced). workflows.test.mjs holds every workflow to it.
// To bump an action: resolve the new tag's commit, change it here and in the
// workflows, in one commit.
export const PINS = {
  "actions/checkout": ["fbc6f3992d24b796d5a048ff273f7fcc4a7b6c09", "v5.1.0"],
  "actions/setup-node": ["a0853c24544627f65ddf259abe73b1d18a591444", "v5.0.0"],
  "actions/upload-artifact": ["b7c566a772e6b6bfb58ed0dc250532a479d7789f", "v6.0.0"],
  "actions/download-artifact": ["018cc2cf5baa6db3ef3c5f8a56943fffe632ef53", "v6.0.0"],
  "actions/attest-build-provenance": ["4d101475d8b20a2381f78447822ac1eab6504dd8", "v4.2.2"],
}
