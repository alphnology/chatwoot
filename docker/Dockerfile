# syntax=docker/dockerfile:1

# Selects the final stage below (final-production / final-development)
ARG RAILS_ENV=production

# pre-build stage
FROM node:24.22.1-alpine as node

# libvips from source: Alpine's package lags upstream (chatwoot #17112)
FROM ruby:3.4.13-alpine3.23 AS libvips
ARG LIBVIPS_VERSION=8.18.7
ARG LIBVIPS_SHA256=5baaead3b0bb20ffdb9e9ff09aa9fda08620923df77b63b436654cb5e0b3bf94
RUN apk add --no-cache build-base meson pkgconf curl xz \
  glib-dev expat-dev libjpeg-turbo-dev libspng-dev libwebp-dev tiff-dev cgif-dev \
  libexif-dev lcms2-dev libimagequant-dev highway-dev \
  && curl -fsSL "https://github.com/libvips/libvips/releases/download/v${LIBVIPS_VERSION}/vips-${LIBVIPS_VERSION}.tar.xz" -o /tmp/vips.tar.xz \
  && echo "${LIBVIPS_SHA256}  /tmp/vips.tar.xz" | sha256sum -c - \
  && tar -xf /tmp/vips.tar.xz -C /tmp \
  && meson setup /tmp/vips-build "/tmp/vips-${LIBVIPS_VERSION}" --prefix=/usr/local --libdir=lib \
    --buildtype=release -Db_ndebug=true -Dauto_features=disabled -Dintrospection=disabled -Dcplusplus=false -Dmodules=disabled \
    -Dzlib=enabled -Djpeg=enabled -Dspng=enabled -Dwebp=enabled -Dtiff=enabled -Dcgif=enabled -Dexif=enabled \
    -Dlcms=enabled -Dimagequant=enabled -Dhighway=enabled \
  && meson compile -C /tmp/vips-build \
  && DESTDIR=/libvips meson install --strip -C /tmp/vips-build \
  && rm -rf /libvips/usr/local/include /libvips/usr/local/share /libvips/usr/local/lib/pkgconfig

FROM ruby:3.4.13-alpine3.23 AS pre-builder

ARG NODE_VERSION="24.22.1"
ARG PNPM_VERSION="10.2.0"
ENV NODE_VERSION=${NODE_VERSION}
ENV PNPM_VERSION=${PNPM_VERSION}

# ARG default to production settings
# For development docker-compose file overrides ARGS
ARG BUNDLE_WITHOUT="development:test"
ENV BUNDLE_WITHOUT ${BUNDLE_WITHOUT}
ENV BUNDLER_VERSION=2.5.16

ARG RAILS_SERVE_STATIC_FILES=true
ENV RAILS_SERVE_STATIC_FILES ${RAILS_SERVE_STATIC_FILES}

ARG RAILS_ENV=production
ENV RAILS_ENV ${RAILS_ENV}

ARG NODE_OPTIONS="--max-old-space-size=4096 --openssl-legacy-provider"
ENV NODE_OPTIONS ${NODE_OPTIONS}

ENV BUNDLE_PATH="/gems"

# One pnpm store for every `pnpm install` in this stage (incl. lib/tasks/build.rake during precompile),
# kept in a BuildKit cache so it never lands in /app
ENV npm_config_store_dir=/root/.cache/pnpm-store

# Native gems (grpc, nokogiri, ffi) install as prebuilt *-linux-musl gems from Gemfile.lock;
# build-base is only needed for the few gems that still compile (pg, google-protobuf, puma, cld3...)
RUN apk add --no-cache \
  openssl \
  build-base \
  linux-headers \
  tzdata \
  postgresql-dev \
  && gem install bundler -v "$BUNDLER_VERSION"

COPY --from=node /usr/local/bin/node /usr/local/bin/
COPY --from=node /usr/local/lib/node_modules /usr/local/lib/node_modules
RUN ln -s /usr/local/lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
  && ln -s /usr/local/lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx \
  && npm install -g pnpm@${PNPM_VERSION}

WORKDIR /app

COPY Gemfile Gemfile.lock ./
# Downloaded .gem files live in a BuildKit cache, so they are reused across builds and never land in the image
RUN --mount=type=cache,target=/gems/ruby/3.4.0/cache \
  bundle install -j"$(nproc)" -r 3

COPY package.json pnpm-lock.yaml ./
RUN --mount=type=cache,target=/root/.cache/pnpm-store \
  HUSKY=0 pnpm i --frozen-lockfile

COPY . /app

# [ALPHNOLOGY] Community Edition build: the Enterprise-licensed code is never shipped in our image,
# so ChatwootApp.enterprise? is false and no enterprise code is loaded in production.
RUN rm -rf /app/enterprise /app/spec/enterprise

# creating a log directory so that image wont fail when RAILS_LOG_TO_STDOUT is false
# https://github.com/chatwoot/chatwoot/issues/701
# vendor/db receives the geoip database at runtime (its unused .onnx model is dockerignored)
RUN mkdir -p /app/log /app/vendor/db

# generate production assets if production environment
# Dependencies were installed above; skip vite_ruby's extra `pnpm install`
RUN --mount=type=cache,target=/root/.cache/pnpm-store \
  if [ "$RAILS_ENV" = "production" ]; then \
  SECRET_KEY_BASE_DUMMY=1 RAILS_LOG_TO_STDOUT=enabled VITE_RUBY_SKIP_ASSETS_PRECOMPILE_INSTALL=true \
  bundle exec rake assets:precompile \
  && rm -rf spec tests node_modules tmp/cache tmp/local_secret.txt app/javascript \
  && find public -name "*.map" -delete; \
  fi

# .git is not in the build context; pass the commit with --build-arg GIT_SHA=$(git rev-parse HEAD)
ARG GIT_SHA
RUN if [ -n "$GIT_SHA" ]; then echo "$GIT_SHA" > /app/.git_sha; fi

# Remove build leftovers: C sources, objects and static libs of compiled gems
RUN find /gems/ruby/3.4.0/gems/ \( -name "*.c" -o -name "*.o" -o -name "*.a" \) -delete \
  && rm -f .gitignore

# runtime base shared by the final stages
FROM ruby:3.4.13-alpine3.23 AS runtime

ARG NODE_VERSION="24.22.1"
ARG PNPM_VERSION="10.2.0"
ENV NODE_VERSION=${NODE_VERSION}
ENV PNPM_VERSION=${PNPM_VERSION}

ARG BUNDLE_WITHOUT="development:test"
ENV BUNDLE_WITHOUT ${BUNDLE_WITHOUT}
ENV BUNDLER_VERSION=2.5.16

ARG EXECJS_RUNTIME="Disabled"
ENV EXECJS_RUNTIME ${EXECJS_RUNTIME}

ARG RAILS_SERVE_STATIC_FILES=true
ENV RAILS_SERVE_STATIC_FILES ${RAILS_SERVE_STATIC_FILES}

ARG RAILS_ENV=production
ENV RAILS_ENV ${RAILS_ENV}
ENV BUNDLE_PATH="/gems"

COPY --from=libvips /libvips/usr/local/ /usr/local/

# apk upgrade picks up Alpine security fixes released after the base image
RUN apk upgrade --no-cache && apk add --no-cache \
  openssl \
  tzdata \
  postgresql-client \
  glib expat libjpeg-turbo libspng libwebp libwebpmux libwebpdemux tiff cgif libexif lcms2 libimagequant libhwy \
  libstdc++ \
  && gem install bundler -v "$BUNDLER_VERSION"

# Restrict libvips to its trusted image loaders when generating variants
ENV VIPS_BLOCK_UNTRUSTED=1

WORKDIR /app

EXPOSE 3000

# production: no compiler, git or node (assets are precompiled and EXECJS_RUNTIME is Disabled)
FROM runtime AS final-production

COPY --from=pre-builder /gems/ /gems/
COPY --from=pre-builder /app /app

# development (docker-compose.yaml): keeps the toolchain for `bundle install` and vite dev
FROM runtime AS final-development

RUN apk add --no-cache build-base linux-headers postgresql-dev git curl

COPY --from=node /usr/local/bin/node /usr/local/bin/
COPY --from=node /usr/local/lib/node_modules /usr/local/lib/node_modules
RUN ln -s /usr/local/lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
  && ln -s /usr/local/lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx \
  && npm install -g pnpm@${PNPM_VERSION} \
  && pnpm --version

COPY --from=pre-builder /gems/ /gems/
COPY --from=pre-builder /app /app

FROM final-${RAILS_ENV}
