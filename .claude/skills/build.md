# Build Skill

Build Crystal projects and targets.

## Usage

```
/build [options] [target]
```

## Options

- `--release` - Build with optimizations (production)
- `--static` - Build static binary
- `--debug` - Include debug symbols
- `--verbose` - Show detailed compilation output
- `--clean` - Clean before building

## Targets

- `example` - Build the playground example app
- `lib` - Build library only (check for errors)
- Default: `lib` (Azu is a library: its `shard.yml` has no targets, so `shards build` fails)

## Examples

```
/build                      # Type-check the library
/build example              # Build example app
/build example --release    # Production build
/build example --release --static   # Static production binary
/build --clean              # Clean and rebuild
```

## Instructions

When this skill is invoked:

1. **Default (no options), or `lib`:** Verify the library compiles

   ```bash
   crystal build src/azu.cr --no-codegen
   ```

2. **With `example` target:** Build playground app

   ```bash
   crystal build playground/example_app.cr -o bin/example_app
   ```

3. **With `--release`:** Optimized production build

   ```bash
   crystal build playground/example_app.cr -o bin/example_app --release
   ```

4. **With `--static`:** Static binary (requires static Crystal)

   ```bash
   crystal build playground/example_app.cr -o bin/example_app --release --static
   ```

5. **With `--debug`:** Include debug info

   ```bash
   crystal build playground/example_app.cr -o bin/example_app --debug
   ```

6. **With `--clean`:** Clean build artifacts first

   ```bash
   rm -rf lib/ bin/
   shards install
   ```

## Build Output

- Binary location: `bin/` directory
- Report build time
- Report binary size for release builds
- List any warnings during compilation

## Troubleshooting

Common build issues:

- **Missing shards:** Run `shards install`
- **Version conflicts:** Check `shard.lock` vs `shard.yml`
- **`undefined symbol: environ` at start:** link with lld (`apt-get install lld`, `export CC="cc -fuse-ld=lld"`)
- **LLVM issues:** Verify Crystal installation
- **Static build fails:** Check for dynamic library dependencies
