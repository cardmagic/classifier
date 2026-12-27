FROM gcr.io/oss-fuzz-base/base-builder:v1
RUN apt-get update && apt-get install -y --no-install-recommends \
    ruby \
    ruby-dev \
    libruby \
    patchelf \
    && rm -rf /var/lib/apt/lists/*
COPY . $SRC/classifier
WORKDIR $SRC/classifier
COPY .clusterfuzzlite/build.sh $SRC/build.sh
