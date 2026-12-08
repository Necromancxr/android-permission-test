FROM ubuntu:24.04@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      coreutils python3 libasound2t64 libdbus-1-3 libegl1 libfontconfig1 libgl1 libglib2.0-0t64 \
      libnss3 libpulse0 libx11-6 libxcomposite1 libxcursor1 libxdamage1 libxext6 libxfixes3 \
      libxi6 libxkbcommon0 libxkbcommon-x11-0 libxrandr2 libxrender1 libxtst6 libxcb-cursor0 \
    && rm -rf /var/lib/apt/lists/*
COPY guest-check.sh /check.sh
COPY release-check.sh /release-check.sh
COPY tap-check.py /tap-check.py
USER 65534:65534
ENTRYPOINT ["/bin/bash", "/check.sh"]
