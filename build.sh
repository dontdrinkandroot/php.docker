#!/bin/sh
BRANCH=$(git branch | sed -n -e 's/^\* \(.*\)/\1/p')

# --pull on every build: the base images (alpine:3.24, dunglas/frankenphp:*-php8.5)
# are repointed at new digests when Alpine or PHP ship updates, including security
# releases. A cached base image would silently rebuild an unpatched image.
docker build --progress=plain --pull -t dontdrinkandroot/php:build-$BRANCH -f build/Dockerfile build/ \
&& docker build --progress=plain --pull -t dontdrinkandroot/php:symfony-base-$BRANCH -f symfony/Dockerfile --target base symfony/ \
&& docker build --progress=plain --pull -t dontdrinkandroot/php:symfony-dev-$BRANCH -f symfony/Dockerfile --target dev symfony/ \
&& docker build --progress=plain --pull -t dontdrinkandroot/php:symfony-prod-$BRANCH -f symfony/Dockerfile --target prod symfony/
