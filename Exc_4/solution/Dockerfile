# ---------- Stage 1: build the Go binary ----------
FROM golang:1.27 AS builder

WORKDIR /app
COPY . /app
# strip possible Windows line endings, then build /app/ordersystem
RUN sed -i 's/\r$//' scripts/build-application.sh \
    && sh scripts/build-application.sh

# ---------- Stage 2: minimal runtime image ----------
FROM alpine AS run

WORKDIR /app
COPY --from=builder /app/ordersystem /app/ordersystem

EXPOSE 3000
CMD ["/app/ordersystem"]
