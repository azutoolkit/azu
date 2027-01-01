# Lint Skill

Run Crystal code linting and formatting checks.

## Usage
```
/lint [options]
```

## Options
- `--fix` - Auto-fix formatting issues
- `--check` - Check only (CI mode)
- `--ameba` - Run Ameba static analysis only
- `--format` - Run crystal format only

## Instructions

When this skill is invoked:

1. **Default behavior (no options):** Run both formatting check and Ameba analysis
   ```bash
   crystal tool format --check --exclude lib --exclude playground/lib --exclude website
   crystal run lib/ameba/bin/ameba.cr -- ./src
   ```

2. **With `--fix`:** Auto-fix formatting issues
   ```bash
   crystal tool format --exclude lib --exclude playground/lib --exclude website
   ```

3. **With `--check`:** CI-compatible check mode
   ```bash
   crystal tool format --check --exclude lib --exclude playground/lib --exclude website && crystal run lib/ameba/bin/ameba.cr -- ./src
   ```

4. **With `--ameba`:** Run only Ameba static analysis
   ```bash
   crystal run lib/ameba/bin/ameba.cr -- ./src
   ```

5. **With `--format`:** Run only formatting
   ```bash
   crystal tool format --exclude lib --exclude playground/lib --exclude website
   ```

## Output Handling

- If formatting issues are found, list the affected files
- If Ameba finds issues, summarize by severity (error, warning, convention)
- For `--fix`, report how many files were modified
- Exit with non-zero status if any issues found (for CI integration)

## Configuration

Ameba is configured via `.ameba.yml` in the project root:
- Max cyclomatic complexity: 10
- Excluded files: a list per rule of the files that broke it when CI started to run Ameba. New code follows every rule:
  do not add a file to a list
