// Axum with a plain `Router`: Axum has no default middleware, and no tower layer is added.
use std::{env, str::FromStr, sync::Arc};

use axum::{
    Json, Router,
    extract::{Path, State},
    http::StatusCode,
    response::Html,
    routing::get,
};
use minijinja::{Environment, context, value::Serde};
use serde::Serialize;
use sqlx::{
    FromRow, SqlitePool,
    sqlite::{SqliteConnectOptions, SqlitePoolOptions},
};

#[derive(Serialize)]
struct Message {
    message: &'static str,
}

#[derive(Serialize)]
struct Resource {
    route: String,
    id: String,
}

#[derive(Serialize, FromRow)]
struct Item {
    id: i64,
    name: String,
    value: i64,
}

#[derive(Serialize)]
struct Product {
    id: u32,
    name: String,
    price: u32,
}

#[derive(Clone)]
struct AppState {
    pool: SqlitePool,
    templates: Arc<Environment<'static>>,
}

type Failure = (StatusCode, String);

fn internal(error: impl std::fmt::Display) -> Failure {
    (StatusCode::INTERNAL_SERVER_ERROR, error.to_string())
}

async fn plaintext() -> &'static str {
    "Hello, World!"
}

async fn json() -> Json<Message> {
    Json(Message { message: "Hello, World!" })
}

async fn resource(n: usize, Path(id): Path<String>) -> Json<Resource> {
    Json(Resource { route: format!("resource{n}"), id })
}

async fn template(State(state): State<AppState>) -> Result<Html<String>, Failure> {
    let items: Vec<Product> = (1..=20)
        .map(|i| Product { id: i, name: format!("Item {i} & <co>"), price: i * 7 })
        .collect();
    let page = state.templates.get_template("items.html").map_err(internal)?;
    page.render(context! { items => Serde(items) }).map(Html).map_err(internal)
}

async fn db_item(State(state): State<AppState>, Path(id): Path<String>) -> Result<Json<Item>, Failure> {
    let id: i64 = id.parse().map_err(|_| (StatusCode::NOT_FOUND, "Not Found".to_string()))?;
    sqlx::query_as::<_, Item>("SELECT id, name, value FROM items WHERE id = ?")
        .bind(id)
        .fetch_optional(&state.pool)
        .await
        .map_err(internal)?
        .map(Json)
        .ok_or((StatusCode::NOT_FOUND, "Not Found".to_string()))
}

async fn db_items(State(state): State<AppState>) -> Result<Json<Vec<Item>>, Failure> {
    sqlx::query_as::<_, Item>("SELECT id, name, value FROM items ORDER BY id LIMIT ?")
        .bind(20_i64)
        .fetch_all(&state.pool)
        .await
        .map(Json)
        .map_err(internal)
}

fn var(name: &str, default: &str) -> String {
    env::var(name).unwrap_or_else(|_| default.to_string())
}

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let pool_size: u32 = var("BENCH_DB_POOL", "4").parse()?;
    // The file must exist (no create_if_missing); journal mode and the other pragmas stay at sqlx's defaults.
    let options = SqliteConnectOptions::from_str(&format!("sqlite://{}", var("BENCH_DB", "benchmark/db/bench.sqlite3")))?;
    let pool = SqlitePoolOptions::new()
        .max_connections(pool_size)
        .min_connections(pool_size)
        .connect_with(options)
        .await?;

    // Parsed once at boot, rendered per request; the .html name turns minijinja's HTML auto-escaping on.
    let mut templates = Environment::new();
    templates.add_template("items.html", include_str!("../templates/items.html"))?;
    let state = AppState { pool, templates: Arc::new(templates) };

    let mut app = Router::new()
        .route("/plaintext", get(plaintext))
        .route("/json", get(json))
        .route("/template", get(template))
        .route("/db/item/{id}", get(db_item))
        .route("/db/items", get(db_items));
    for n in 0..100 {
        app = app.route(&format!("/api/v1/resource{n}/{{id}}"), get(move |id: Path<String>| resource(n, id)));
    }

    let address = format!("{}:{}", var("HOST", "127.0.0.1"), var("PORT", "3000"));
    let listener = tokio::net::TcpListener::bind(&address).await?;
    axum::serve(listener, app.with_state(state)).await?;
    Ok(())
}
