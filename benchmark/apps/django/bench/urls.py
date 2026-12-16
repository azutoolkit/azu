from django.urls import path

from . import views

urlpatterns = [
    path("plaintext", views.plaintext),
    path("json", views.json),
    path("template", views.template),
    path("db/item/<int:id>", views.db_item),
    path("db/items", views.db_items),
]

# 100 separately registered parameterised routes.
for n in range(100):
    urlpatterns.append(path("api/v1/resource%d/<str:id>" % n, views.resource, {"route": "resource%d" % n}))
