package bench;

import java.io.IOException;

import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;

import org.springframework.boot.web.servlet.FilterRegistrationBean;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.web.filter.OncePerRequestFilter;
import org.springframework.web.util.ContentCachingResponseWrapper;

/**
 * The one addition to the default stack, on /template only. Thymeleaf flushes the response writer when it has
 * rendered a view (with and without spring.thymeleaf.servlet.produce-partial-output-while-processing), so Tomcat
 * answers chunked. The benchmark contract wants a Content-Length: this filter buffers the page with Spring's
 * ContentCachingResponseWrapper, which sets the length when it copies the body to the response.
 */
@Configuration
public class TemplateContentLength {
    @Bean
    FilterRegistrationBean<OncePerRequestFilter> templateContentLengthFilter() {
        var registration = new FilterRegistrationBean<OncePerRequestFilter>(new OncePerRequestFilter() {
            @Override
            protected void doFilterInternal(HttpServletRequest request, HttpServletResponse response, FilterChain chain)
                    throws ServletException, IOException {
                var buffered = new ContentCachingResponseWrapper(response);
                chain.doFilter(request, buffered);
                buffered.copyBodyToResponse();
            }
        });
        registration.addUrlPatterns("/template");
        return registration;
    }
}
