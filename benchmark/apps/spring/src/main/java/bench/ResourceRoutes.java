package bench;

import java.lang.reflect.Method;

import org.springframework.context.annotation.Configuration;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.RequestMethod;
import org.springframework.web.bind.annotation.ResponseBody;
import org.springframework.web.servlet.mvc.method.RequestMappingInfo;
import org.springframework.web.servlet.mvc.method.annotation.RequestMappingHandlerMapping;

/** Registers GET /api/v1/resource0/{id} .. /api/v1/resource99/{id} as 100 separate handler mappings. */
@Configuration
public class ResourceRoutes {
    record Resource(String route, String id) {
    }

    static class ResourceHandler {
        private final String route;

        ResourceHandler(String route) {
            this.route = route;
        }

        @ResponseBody
        public Resource show(@PathVariable String id) {
            return new Resource(route, id);
        }
    }

    ResourceRoutes(RequestMappingHandlerMapping mapping) throws NoSuchMethodException {
        Method show = ResourceHandler.class.getMethod("show", String.class);
        for (int n = 0; n < 100; n++) {
            String route = "resource" + n;
            RequestMappingInfo info = RequestMappingInfo.paths("/api/v1/" + route + "/{id}")
                    .methods(RequestMethod.GET)
                    .options(mapping.getBuilderConfiguration())
                    .build();
            mapping.registerMapping(info, new ResourceHandler(route), show);
        }
    }
}
