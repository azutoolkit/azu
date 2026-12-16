<?php

// The framework's default sqlite connection, pointed at the benchmark database (read only: no migrations).
return [
    'default' => 'sqlite',
    'connections' => [
        'sqlite' => [
            'driver' => 'sqlite',
            'database' => env('BENCH_DB', base_path('../../db/bench.sqlite3')),
            'prefix' => '',
            'foreign_key_constraints' => true,
        ],
    ],
];
