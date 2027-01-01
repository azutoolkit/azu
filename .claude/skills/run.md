# Run Skill

Run Crystal applications and examples.

## Usage
```
/run [options] [target]
```

## Options
- `--port <port>` - Specify server port (default: 4000)
- `--host <host>` - Specify host binding (default: 127.0.0.1 in development, 0.0.0.0 elsewhere)
- `--env <env>` - Set environment (development, test, production)
- `--watch` - Enable file watching for auto-reload

## Targets
- `example` - Run the playground example app (default)
- `<file.cr>` - Run specific Crystal file

## Examples
```
/run                        # Run example app
/run --port 3000            # Run on port 3000
/run --env production       # Run in production mode
/run playground/azu_cql_demo.cr  # Run another app
```

## Instructions

When this skill is invoked:

1. **Default (no options):** Run example application
   ```bash
   crystal run playground/example_app.cr
   ```

2. **With `--port`:** Set custom port
   ```bash
   PORT=3000 crystal run playground/example_app.cr
   ```

3. **With `--host`:** Set custom host
   ```bash
   HOST=0.0.0.0 CRYSTAL_ENV=development crystal run playground/example_app.cr
   ```

4. **With `--env`:** Set environment
   ```bash
   CRYSTAL_ENV=production crystal run playground/example_app.cr
   ```
   Production needs its secrets (`CSRF_SECRET`, and `SPARK_SECRET` with Spark): without them the app does not boot.

5. **With `--watch`:** Enable file watching (requires sentry or similar)
   ```bash
   # If sentry is available:
   sentry -r playground/example_app.cr
   # Otherwise, manual restart required
   crystal run playground/example_app.cr
   ```

6. **With custom file:** Run specified file
   ```bash
   crystal run <file.cr>
   ```

## Server Output

After starting, report:
- Server URL (http://host:port)
- Environment mode
- Available endpoints (from router)
- Hot-reload status (if enabled)

## Development Tools

When running in development mode:
- Template hot-reload enabled
- Detailed error pages shown
- With `PERFORMANCE_MONITORING=true` (set for the build and the run), the example app has the dev dashboard at
  `/dev-dashboard` and performance monitoring

## Stopping

The server runs in foreground. To stop:
- Press Ctrl+C
- If it runs in the background, stop that process (SIGTERM shuts it down gracefully)
