<?php

namespace App\Models;

use Illuminate\Database\Eloquent\Model;

// Table `items` (id, name, value): no created_at / updated_at columns.
class Item extends Model
{
    public $timestamps = false;
}
