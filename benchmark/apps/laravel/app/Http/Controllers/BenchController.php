<?php

namespace App\Http\Controllers;

use App\Models\Item;
use Illuminate\Contracts\View\View;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Response;

class BenchController extends Controller
{
    public function plaintext(): Response
    {
        return response('Hello, World!')->header('Content-Type', 'text/plain');
    }

    public function json(): JsonResponse
    {
        return response()->json(['message' => 'Hello, World!']);
    }

    // Route parameters arrive in the order the router holds them: the URI's {id}, then the route's default.
    public function resource(string $id, string $route): JsonResponse
    {
        return response()->json(['route' => $route, 'id' => $id]);
    }

    public function template(): View
    {
        $items = [];
        for ($i = 1; $i <= 20; $i++) {
            $items[] = ['id' => $i, 'name' => "Item {$i} & <co>", 'price' => $i * 7];
        }

        return view('items', ['items' => $items]);
    }

    public function item(string $id): JsonResponse
    {
        return response()->json(Item::findOrFail($id));
    }

    public function items(): JsonResponse
    {
        return response()->json(Item::orderBy('id')->limit(20)->get());
    }
}
