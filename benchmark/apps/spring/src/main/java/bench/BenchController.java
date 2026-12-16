package bench;

import java.util.List;
import java.util.stream.IntStream;

import org.springframework.http.MediaType;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Controller;
import org.springframework.ui.Model;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.ResponseBody;
import org.springframework.web.server.ResponseStatusException;

@Controller
public class BenchController {
    record Message(String message) {
    }

    record Product(int id, String name, int price) {
    }

    private static final List<Product> PRODUCTS = IntStream.rangeClosed(1, 20)
            .mapToObj(i -> new Product(i, "Item " + i + " & <co>", i * 7))
            .toList();

    private final ItemRepository items;

    BenchController(ItemRepository items) {
        this.items = items;
    }

    @GetMapping(value = "/plaintext", produces = MediaType.TEXT_PLAIN_VALUE)
    @ResponseBody
    String plaintext() {
        return "Hello, World!";
    }

    @GetMapping("/json")
    @ResponseBody
    Message json() {
        return new Message("Hello, World!");
    }

    @GetMapping("/template")
    String template(Model model) {
        model.addAttribute("items", PRODUCTS);
        return "items";
    }

    @GetMapping("/db/item/{id}")
    @ResponseBody
    Item item(@PathVariable long id) {
        return items.findById(id).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND));
    }

    @GetMapping("/db/items")
    @ResponseBody
    List<Item> items() {
        return items.findTop20ByOrderById();
    }
}
