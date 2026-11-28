# fixtures/

- `golden/` (committed): outputs produced by the ORIGINAL Windows TWX (under Wine in Docker)
  that the port must reproduce: `.cts` from the corpus, `.xdb` dumps, replay transcripts.
  Regenerating goldens requires explicit owner approval. Never edit them to make a test pass.
- `private/` (gitignored): real user files (`.xdb`, `TWXSetup.dat`, `.cap`) from Windows
  installs. Tests that need them skip with a clear message when absent.
