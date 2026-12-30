# GnuCOBOL 3.2 from Ubuntu 26.04: the base image pinned by tag and digest, the
# compiler and its runtime library by package version.
FROM ubuntu:26.04@sha256:a8417def3fc37c2d8cf513fe69ef871d415a45a27847779fae461c5047710edd AS build
RUN apt-get update \
 && apt-get install -y --no-install-recommends gnucobol3=3.2-4build1 python3 \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY cobrew.cob train.py inline.py ./
# Expand hot paragraphs as COBOL before translating with GnuCOBOL.
RUN python3 inline.py cobrew.cob > expanded.cob && mv expanded.cob cobrew.cob
# Compile the same unmodified GnuCOBOL output twice. The training client
# and GCC profile stay in this build stage.
RUN cobc -free -x -C -O3 -fstatic-call cobrew.cob \
 && flags="-std=gnu17 -O3 -march=x86-64-v3 -fsigned-char -Wno-pointer-sign -Wl,--export-dynamic" \
 && gcc $flags cobrew.c -lcob -o cobrew -fprofile-generate \
 && python3 train.py \
 && gcc $flags cobrew.c -lcob -o cobrew -fprofile-use -fprofile-correction -Werror=missing-profile \
 && strip --strip-unneeded cobrew

FROM ubuntu:26.04@sha256:a8417def3fc37c2d8cf513fe69ef871d415a45a27847779fae461c5047710edd
RUN apt-get update \
 && apt-get install -y --no-install-recommends libcob4t64=3.2-4build1 \
 && rm -rf /var/lib/apt/lists/*
COPY --from=build /src/cobrew /cobrew
EXPOSE 8080
CMD ["/cobrew"]
