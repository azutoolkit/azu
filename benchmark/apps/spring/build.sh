#!/usr/bin/env bash
# Builds the fat jar (dependencies go to target/m2, inside this directory) and writes the launcher bin/spring.
set -euo pipefail
cd "$(dirname "$0")"

jar=target/spring.jar
if [ ! -f "$jar" ] || [ -n "$(find pom.xml src -newer "$jar" -print -quit)" ]; then
  mvn -q -B -DskipTests -Dmaven.repo.local="$PWD/target/m2" package
fi

mkdir -p bin
cat > bin/spring <<'LAUNCHER'
#!/usr/bin/env bash
# JVM defaults only: no heap, GC or JIT flags, and none inherited from the environment.
unset JAVA_TOOL_OPTIONS _JAVA_OPTIONS JDK_JAVA_OPTIONS
exec java -jar "$(cd "$(dirname "$0")/.." && pwd)/target/spring.jar"
LAUNCHER
chmod +x bin/spring
