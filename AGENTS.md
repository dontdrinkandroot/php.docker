# AGENTS.md

## Project Overview

`php.docker` builds and publishes reusable Docker images for PHP development and deployment. The repository contains two image families:

- `build/`: a general-purpose PHP 8.5 build image based on Alpine Linux 3.25, with Composer, Node.js 26, pnpm/yarn, common PHP extensions, and Xdebug.
- `symfony/`: FrankenPHP images for Symfony applications, based on FrankenPHP 1.14.2 and PHP 8.5.

There is no application source code, Composer project, JavaScript project, or automated unit-test suite in this repository. Changes primarily affect Docker build inputs, runtime shell scripts, PHP configuration, and Caddy configuration.

## Repository Layout

- `README.md`: supported images, variants, environment variables, and runtime features.
- `build/Dockerfile`: general-purpose PHP build image.
- `build/files/`: configuration and helper files copied into the build image, including `memory-limit.ini` which hardcodes `memory_limit = 512M`.
- `symfony/Dockerfile`: multi-stage FrankenPHP image definition.
- `symfony/files/docker-entrypoint`: runtime wrapper that writes PHP settings, clears Symfony cache, optionally dumps Composer environment, and optionally runs Doctrine migrations before delegating to the upstream entrypoint.
- `symfony/files/*.ini`: PHP configuration for assertions, Xdebug, and production tuning.
- `symfony/files/*.Caddyfile`: development and production Caddy/FrankenPHP configuration.
- `symfony/files/caddy-*`: runtime helpers for SPA rewrites and Messenger consumers.
- `build.sh`: builds all local image variants using the current Git branch in each tag.
- `deploy.sh`: pushes the four tags produced by `build.sh`.
- `.github/workflows/main.yaml`: builds and publishes all images to Docker Hub and GHCR on branch pushes, weekly schedule, or manual dispatch.

## Build Dockerfile

`build/Dockerfile` is a single-stage image on `alpine:3.25`. PHP 8.5 comes from Alpine's `community` repository as `php85` plus per-extension packages (`php85-*`, `php85-pecl-*`), and `/usr/bin/php` is symlinked to `/usr/bin/php85`. Composer is installed from `getcomposer.org`, and `pnpm`/`yarn` come from the Alpine repository (pnpm 11; `nodejs` is 26 on 3.25, up from 24 on 3.24). PHP config is copied into `/etc/php85/conf.d/`. In the `apk add` list, `openssh-client` is a virtual package provided by `openssh-client-default` (which pulls in `openssh-client-common`), so it does not appear as a real package name in the APKINDEX.

Bumping the Alpine version requires checking that every `php85-*` package in the `apk add` list still exists on the new branch — `dl-cdn.alpinelinux.org/alpine/vX.YZ/{main,community}/x86_64/APKINDEX.tar.gz` lists them without building. Alpine also bumps `pnpm` with each release, which can change lockfile compatibility for consumers.

## Symfony Dockerfile

The Symfony Dockerfile has three usable targets:

- `base`: custom FrankenPHP binary with `caddy-cbrotli` and `caddy-supervisor`, Composer, and required PHP extensions. It exposes ports `80`, `443`, and `443/udp`.
- `dev`: development `php.ini`, Xdebug, Node.js 24, pnpm, assertions, and the development Caddyfile. It defaults `RUN_DOCTRINE_MIGRATIONS=0` and `DUMP_COMPOSER_ENV=0`.
- `prod`: production `php.ini`, supervisor directory, production PHP tuning, production Caddyfile, and startup tasks enabled by default. It defaults `RUN_DOCTRINE_MIGRATIONS=1` and `DUMP_COMPOSER_ENV=1`.

The build context for this Dockerfile is `symfony/`, not the repository root. Files referenced by `COPY` must remain inside that context. The custom binary is built with CGO enabled and FrankenPHP/Caddy modules compiled through `xcaddy`; changes to upstream versions or modules can substantially affect build time and compatibility.

## Common Commands

Build every image locally:

```sh
./build.sh
```

Build one target directly:

```sh
docker build --progress=plain --pull -t local/symfony-base -f symfony/Dockerfile --target base symfony/
docker build --progress=plain --pull -t local/symfony-dev -f symfony/Dockerfile --target dev symfony/
docker build --progress=plain --pull -t local/symfony-prod -f symfony/Dockerfile --target prod symfony/
```

Build the general-purpose image:

```sh
docker build --progress=plain --pull -t local/php-build -f build/Dockerfile build/
```

Push the branch-tagged images, only when explicitly intended:

```sh
./deploy.sh
```

There are no repository test commands. The minimum useful validation for Dockerfile or copied runtime-file changes is to build the affected target with `docker build`. Prefer `--progress=plain` for actionable build output. If Docker is unavailable, perform static checks and state that the image build could not be run.

## Runtime Contract

The Symfony image uses `/app` as its working directory and runs as `www-data` in the `dev` and `prod` targets. The entrypoint is `/usr/local/bin/docker-entrypoint`; the default command runs FrankenPHP with `/etc/frankenphp/Caddyfile`.

The entrypoint applies these environment variables:

- `PHP_MEMORY_LIMIT` defaults to `512M`.
- `PHP_UPLOAD_MAX_FILESIZE` defaults to `128M`.
- `PHP_POST_MAX_SIZE` defaults to `146M`.
- `PHP_MAX_EXECUTION_TIME` defaults to `30` seconds.
- `DUMP_COMPOSER_ENV=1` runs `composer dump-env prod` at startup.
- `RUN_DOCTRINE_MIGRATIONS=1` waits for `DATABASE_URL`, checks database connectivity for up to 60 seconds, and runs all-or-nothing migrations when migration files exist.

Startup work is only performed when the first argument is `frankenphp`, `php`, or `bin/console`. Preserve this behavior unless intentionally changing how ad hoc container commands work. The entrypoint always ends by delegating to `docker-php-entrypoint` with `exec`.

The dev and prod Caddyfiles use native Caddyfile env substitution (`{$VAR:default}`) for bounded thread/worker counts:

- `FRANKENPHP_NUM_THREADS` defaults to `2` and counts only the threads serving requests no worker handles.
- `FRANKENPHP_WORKER_COUNT` defaults to `2` and comes on top of `num_threads`, so the default total is 4 threads.
- Worst-case PHP memory is roughly `(num_threads + worker count) * PHP_MEMORY_LIMIT`.
- Do not set `max_threads` unless autoscaling is intended: it caps all threads including workers, and startup fails when it is below `num_threads` plus the worker threads.
- Values must be valid integers when set; without these directives FrankenPHP defaults to what is left of 2x the CPU count once workers have their threads (minimum 1 regular thread).

Since FrankenPHP 1.13 the worker count sub-directive is `num` (not `count` as in older docs/versions). `num_threads` changed meaning in 1.13: before it was a total including worker threads, and 1.12 required it to be greater than the worker count. Any config brought over from 1.12 needs `num_threads` reduced by the worker count to keep the same thread total.

## Change Guidelines

- Keep Docker build contexts and `COPY` paths correct. A file added outside `build/` or `symfony/` cannot be copied by those Dockerfiles without changing the context and build workflows.
- Keep `dev` and `prod` behavior explicit. Changes to `base` are inherited by both variants and may affect production.
- Preserve executable permissions for shell helpers copied with `--chmod=755`.
- Keep shell scripts POSIX `sh` compatible; they run inside minimal container images.
- Avoid embedding credentials, registry tokens, or environment-specific secrets in Dockerfiles, workflows, or image layers.
- Update `README.md` when changing image tags, exposed ports, supported extensions, environment variables, startup behavior, or user-visible features.
- Do not push images as part of ordinary validation. `deploy.sh` publishes to registries and should only be used for an intentional release/publish operation.
- Do not modify generated IDE metadata under `.idea/` unless the task specifically requires it.

## Base Images and Security Updates

Both Dockerfiles build on floating tags: `alpine:3.25` in `build/Dockerfile` and `dunglas/frankenphp:${FRANKENPHP_VERSION}-php8.5` in `symfony/Dockerfile`. Those tags are repointed at new digests when Alpine or PHP ship updates, including security releases, so a build that reuses a cached base image produces an image that looks current but is not.

- `build.sh` passes `--pull` on every `docker build`, and every `docker/build-push-action` step in `.github/workflows/main.yaml` sets `pull: true`. Keep both when adding build steps.
- Verify the PHP patch level inside a fresh image rather than trusting the tag: `docker run --rm <image> php -v`.
- The two families take PHP from different sources and can therefore ship different patch levels: `symfony/` inherits PHP from the FrankenPHP base image (8.5.14 as of FrankenPHP 1.14.2), `build/` gets `php85` from Alpine (`8.5.14-r0` on v3.25 as of 2026-12-18, matching the symfony image). Alpine's secdb (`https://secdb.alpinelinux.org/v3.25/community.json`) usually announces a version before the package index carries it, so a security fix can be listed as pending while the repo still serves the old apk. Check with `curl -fsS https://dl-cdn.alpinelinux.org/alpine/v3.25/community/x86_64/ | grep -o 'php85-8\.[0-9.]*-r[0-9]*\.apk'`; once the new build appears, the scheduled CI run or a manual `./build.sh` picks it up with no Dockerfile change.
- FrankenPHP Docker tags are rebuilt with the newest PHP patch level independently of the FrankenPHP release, so an older `FRANKENPHP_VERSION` can already contain a newer PHP (for example `1.13.1-php8.5` was republished with PHP 8.5.12). Bump the version for the FrankenPHP fixes, and check the `PHP_VERSION` env var of the manifest (`docker manifest inspect dunglas/frankenphp:<tag>`) for the PHP fix.
- Upstream reference points when a PHP security release lands: `docker-library/php` (maintains `library/php`; PHP 8.5 and older use the `-zts` variants FrankenPHP needs, PHP 8.6 dropped them), `docker-library/official-images` PRs, `pkgs.alpinelinux.org` for the Alpine `php85` package, and `php/frankenphp` release notes.
- FrankenPHP rebuilds its Docker tags from a daily scheduled workflow, so a Docker Hub tag can change digest without an upstream release. A new FrankenPHP version tag is only cut manually after the rebuilt PHP base images exist.

## CI and Image Tags

GitHub Actions sanitizes branch names before using them in tags, replacing slashes and unsupported characters. The local `build.sh` and `deploy.sh` scripts use the raw current branch name, so branch names containing characters invalid for Docker tags may require manual handling locally. CI publishes each image to both Docker Hub (`dontdrinkandroot/php`) and GHCR (`ghcr.io/<repository-owner>/php`).

## Self-Update Instruction

This guidelines file is a living document and MUST be actively maintained by the LLM Agent.

* **Trigger:** Whenever significant changes are made to the tech stack, project structure, coding guidelines, or key features, the LLM Agent MUST immediately update this file (`AGENTS.md`) to reflect the current state of the project.
* **Content:** 
    * Add any information that could have helped the agent to solve the task more efficiently or in fewer steps.
    * Remove outdated, obsolete, or incorrect information.
    * Ensure all tech stack versions and library names are accurate.
    * Make sure the most important features are clearly documented.
    * Keep the project structure up to date so that the most important files and directories are visible at a glance.
* **Proactivity:** Do not wait for explicit instructions to update these guidelines if you identify a discrepancy between the guidelines and the actual codebase.
