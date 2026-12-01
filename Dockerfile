# AgentMeter - container image for the offline demo.
#
#   docker build -t agentmeter .
#   docker run --rm agentmeter
#
# Runs the whole flow inside the container: a local Aevum-compatible chain (id 44005,
# Shanghai EVM), a 6-decimal tUSD8 stand-in, Meter, the metered HTTP API, and two agents
# (one paying its own gas, one holding tUSD8 but zero gas). Nothing leaves the container.
FROM node:24-bookworm

RUN apt-get update \
 && apt-get install -y --no-install-recommends curl git ca-certificates python3 \
 && rm -rf /var/lib/apt/lists/*
RUN curl -L https://foundry.paradigm.xyz | bash \
 && /root/.foundry/bin/foundryup

ENV PATH="/root/.foundry/bin:${PATH}"

WORKDIR /app
COPY service/package.json service/package-lock.json ./service/
RUN cd service && npm ci --omit=dev --no-audit --no-fund || npm install --no-audit --no-fund

COPY . .
RUN cd contracts \
 && forge install foundry-rs/forge-std@v1.9.4 --no-commit \
 && forge install OpenZeppelin/openzeppelin-contracts@v5.0.2 --no-commit \
 && forge build

EXPOSE 8402
ENTRYPOINT ["bash", "docker/entrypoint.sh"]