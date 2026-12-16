from django.http import HttpResponse, JsonResponse
from django.shortcuts import get_object_or_404, render

from .models import Item

COMPACT = {"separators": (",", ":")}
ITEMS = [{"id": i, "name": f"Item {i} & <co>", "price": i * 7} for i in range(1, 21)]


def plaintext(request):
    return HttpResponse("Hello, World!", content_type="text/plain")


def json(request):
    return JsonResponse({"message": "Hello, World!"}, json_dumps_params=COMPACT)


def template(request):
    return render(request, "items.html", {"items": ITEMS})


def resource(request, id, route):
    return JsonResponse({"route": route, "id": id}, json_dumps_params=COMPACT)


def db_item(request, id):
    item = get_object_or_404(Item, pk=id)
    return JsonResponse({"id": item.id, "name": item.name, "value": item.value}, json_dumps_params=COMPACT)


def db_items(request):
    items = Item.objects.order_by("id")[:20]
    rows = [{"id": item.id, "name": item.name, "value": item.value} for item in items]
    return JsonResponse(rows, safe=False, json_dumps_params=COMPACT)
