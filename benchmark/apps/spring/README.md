# spring

Spring Boot 4.2.0 (Spring Framework 7.1.0, Spring MVC) on embedded Tomcat 11.0.27, Java 21 (OpenJDK 21.0.13).
Every version comes from the `spring-boot-starter-parent` 4.2.0 dependency management pinned in `pom.xml`.

- **Server**: Tomcat's defaults: NIO connector, platform-thread pool of up to 200 threads (10 kept), virtual threads
  off (`spring.threads.virtual.enabled` is false by default). One JVM, default flags: no heap, GC or JIT option.
  Pinned to one core the JVM picks the serial collector by itself, and its JIT compiler threads share that core.
- **Routes**: annotated `@Controller` methods; the 100 `/api/v1/resourceN/{id}` routes are 100 mappings registered in
  a loop with `RequestMappingHandlerMapping.registerMapping` (`ResourceRoutes.java`).
- **JSON**: Jackson 3.1.8 through Spring's message converter, from records and the JPA entity.
- **Template**: Thymeleaf 3.1.7 (`templates/items.html`, `th:each`/`th:class`/`th:text`), template cache on (default).
- **Data**: Spring Data JPA 4.2.0 with Hibernate ORM 7.4.15 (entity `Item`, `JpaRepository.findById` and the
  derived query `findTop20ByOrderById`), xerial sqlite-jdbc 3.53.4.0, Hibernate's community `SQLiteDialect`, HikariCP 7.1.0
  with `maximumPoolSize = minimumIdle = BENCH_DB_POOL` (4). Each repository call runs in its own read-only
  transaction (Spring Data's default); `ddl-auto=none`.
- **Defaults left on**: `spring.jpa.open-in-view` (true: an `EntityManager` is opened and closed around every request,
  also the ones without a query), the default filters (character encoding, form content, request context), the
  whitelabel error handling, `Date` header. No access log (Tomcat's default), no compression (default).
- **Changed**: root log level WARN and no banner; server address and port from `HOST`/`PORT`.
- **Added**: one servlet filter, on `/template` only (`TemplateContentLength.java`). Thymeleaf's view flushes the
  response, so Tomcat would answer chunked; the filter buffers the page with Spring's `ContentCachingResponseWrapper`
  so the response has a `Content-Length`, as the contract requires. It costs Spring one extra copy of the page.

`./build.sh` (JDK 21, Maven 3.9) runs `mvn -q -B -DskipTests package` with its repository in `target/m2` and writes
`bin/spring`, which runs the fat jar. The JVM compiles hot code as it runs: the first seconds under load are slower.
