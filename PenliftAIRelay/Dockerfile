# The Penlift AI relay. Build from the repository root, which holds the shared core:
#   docker build -f PenliftAIRelay/Dockerfile -t penlift-ai-relay .
FROM swift:6.2-noble AS build
WORKDIR /src
COPY CNCCore CNCCore
COPY PenliftAIRelay PenliftAIRelay
WORKDIR /src/PenliftAIRelay
RUN swift build -c release --product penlift-ai-relay --static-swift-stdlib

FROM swift:6.2-noble-slim
COPY --from=build /src/PenliftAIRelay/.build/release/penlift-ai-relay /usr/local/bin/penlift-ai-relay
# The counts are kept here. Mount a volume at /data, or they are lost on every deploy.
ENV LEDGER_PATH=/data/ledger.json
EXPOSE 8080
CMD ["penlift-ai-relay"]
