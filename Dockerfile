# Twin Penguin Rush room relay — small native binary, no dependencies.
FROM dart:stable AS build
WORKDIR /app
COPY relay.dart .
RUN dart compile exe relay.dart -o /app/relay

FROM scratch
COPY --from=build /runtime/ /
COPY --from=build /app/relay /app/relay
ENV PORT=8787
EXPOSE 8787
CMD ["/app/relay"]
