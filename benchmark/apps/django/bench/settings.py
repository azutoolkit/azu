# Settings as `django-admin startproject` writes them (Django 6.1), with production values:
# DEBUG off, the benchmark database, and nothing that depends on a static files setup.
import os
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent.parent

# A fixed dummy key: this app only serves a benchmark and holds no secret.
SECRET_KEY = "benchmark-only-not-a-secret-0123456789abcdefghijklmnopqrstuv"

DEBUG = False

ALLOWED_HOSTS = ["127.0.0.1", "localhost"]

INSTALLED_APPS = [
    "django.contrib.admin",
    "django.contrib.auth",
    "django.contrib.contenttypes",
    "django.contrib.sessions",
    "django.contrib.messages",
    "django.contrib.staticfiles",
    "bench",
]

MIDDLEWARE = [
    "django.middleware.security.SecurityMiddleware",
    "django.contrib.sessions.middleware.SessionMiddleware",
    "django.middleware.common.CommonMiddleware",
    "django.middleware.csrf.CsrfViewMiddleware",
    "django.contrib.auth.middleware.AuthenticationMiddleware",
    "django.contrib.messages.middleware.MessageMiddleware",
    "django.middleware.clickjacking.XFrameOptionsMiddleware",
]

ROOT_URLCONF = "bench.urls"

# Without an explicit "loaders" option and with DEBUG off, Django wraps the loaders in its cached loader.
TEMPLATES = [
    {
        "BACKEND": "django.template.backends.django.DjangoTemplates",
        "DIRS": [],
        "APP_DIRS": True,
        "OPTIONS": {
            "context_processors": [
                "django.template.context_processors.request",
                "django.contrib.auth.context_processors.auth",
                "django.contrib.messages.context_processors.messages",
            ],
        },
    },
]

WSGI_APPLICATION = "bench.wsgi.application"

# The suite's SQLite file. Django has no connection pool for SQLite: each worker thread keeps one connection,
# kept open between requests by CONN_MAX_AGE (the default, 0, opens and closes one per request).
DATABASES = {
    "default": {
        "ENGINE": "django.db.backends.sqlite3",
        "NAME": os.environ.get("BENCH_DB", BASE_DIR.parent.parent / "db" / "bench.sqlite3"),
        "CONN_MAX_AGE": None,
    }
}

LANGUAGE_CODE = "en-us"
TIME_ZONE = "UTC"
USE_I18N = True
USE_TZ = True

STATIC_URL = "static/"
