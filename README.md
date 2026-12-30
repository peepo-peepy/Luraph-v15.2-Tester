# Luraph v15.2 Deobfuscator

Runs the Luraph v15.2 engine against a raw Lua/Luau URL using GitHub Actions.

## Run

Open Actions, choose "Luraph v15.2 Deobfuscate from URL", and select
"Run workflow".

The workflow writes primary output to build/libs/ and uploads work/,
build/, and logs/ as an Actions artifact.

## Inputs

- script_url: raw URL of the input Lua/Luau file (required)
- output_name: output basename (default: deobfuscated)
- engine_ref: engine repository ref (default: main)
- depth: nested VM layers (default: 4)
- engine_timeout: per-run timeout in seconds (default: 300)
- devirt_root_seq: prototype sequence to lift (default: 29)
- devirt_rounds: devirtualizer rounds (default: 600)
- max_runs: sandbox run attempts (default: 20)
- cfg_json: optional sandbox configuration JSON
- commit_back: commit build/libs/ output to this branch (default: true)

The workflow requires Actions to have repository contents write permission
for commit-back. The output commit stages only build/libs/.
