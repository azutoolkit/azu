<?php

use App\Http\Controllers\BenchController;
use Illuminate\Support\Facades\Route;

Route::get('/plaintext', [BenchController::class, 'plaintext']);
Route::get('/json', [BenchController::class, 'json']);
Route::get('/template', [BenchController::class, 'template']);
Route::get('/db/item/{id}', [BenchController::class, 'item']);
Route::get('/db/items', [BenchController::class, 'items']);

// 100 separately registered parameterised routes (controller actions, so `route:cache` works).
for ($n = 0; $n < 100; $n++) {
    Route::get("/api/v1/resource{$n}/{id}", [BenchController::class, 'resource'])->defaults('route', "resource{$n}");
}
