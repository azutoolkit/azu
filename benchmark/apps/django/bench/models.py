from django.db import models


class Item(models.Model):
    name = models.TextField()
    value = models.IntegerField()

    class Meta:
        managed = False  # the table belongs to the benchmark suite: no migration touches it
        db_table = "items"
