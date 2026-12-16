<?php

// Only what differs from the framework's defaults (vendor/laravel/framework/config/app.php is merged underneath).
// Laravel apps set these in `.env`; they are fixed here so the benchmark has no uncommitted configuration.
return [
    'env' => 'production',
    'debug' => false,
    // A fixed dummy key (cookie encryption needs one). Benchmark only: never reuse it.
    'key' => 'base64:YmVuY2htYXJrLW9ubHktZHVtbXkta2V5LTMyYnl0ZXM=',
];
