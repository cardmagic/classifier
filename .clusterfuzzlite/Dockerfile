FROM gcr.io/oss-fuzz-base/base-builder@sha256:537cfa3365da273fdf71647f1a3d88da11322020e234e3378a530f9f5ada1b36
RUN apt-get update && apt-get install -y --no-install-recommends \
    ruby \
    ruby-dev \
    libruby \
    patchelf \
    && rm -rf /var/lib/apt/lists/*
COPY . $SRC/classifier
WORKDIR $SRC/classifier
COPY .clusterfuzzlite/build.sh $SRC/build.sh
