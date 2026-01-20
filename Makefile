# Makefile for Inventory Reservation System

.PHONY: help build run test clean docker-up docker-down loadtest migrate

help: ## Show this help message
	@echo 'Usage: make [target]'
	@echo ''
	@echo 'Available targets:'
	@awk 'BEGIN {FS = ":.*?## "} /^[a-zA-Z_-]+:.*?## / {printf "  %-15s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

build: ## Build the Go binary
	go build -o bin/server ./cmd/server

run: ## Run the server locally
	go run ./cmd/server/main.go

test: ## Run tests
	go test -v -race -coverprofile=coverage.out ./...

coverage: test ## Show test coverage
	go tool cover -html=coverage.out

clean: ## Clean build artifacts
	rm -rf bin/
	rm -f coverage.out
	rm -rf loadtest/results/

docker-up: ## Start all services with Docker Compose
	docker-compose up --build -d
	@echo "Waiting for services to be healthy..."
	@sleep 10
	@echo "Services ready!"
	@echo "API: http://localhost:8080"
	@echo "Metrics: http://localhost:9091/metrics"

docker-down: ## Stop all Docker services
	docker-compose down -v

docker-logs: ## Show Docker logs
	docker-compose logs -f

migrate: ## Run database migrations
	chmod +x scripts/migrate.sh
	./scripts/migrate.sh

loadtest: ## Run load test
	chmod +x loadtest/run.sh
	./loadtest/run.sh

loadtest-custom: ## Run load test with custom parameters (VUS=200 DURATION=3m make loadtest-custom)
	chmod +x loadtest/run.sh
	VUS=$(VUS) DURATION=$(DURATION) ITEM_ID=$(ITEM_ID) ./loadtest/run.sh

status: ## Check inventory status
	@curl -s http://localhost:8080/inventory/item-003 | jq

reserve: ## Test reserve endpoint
	@curl -X POST http://localhost:8080/reserve \
		-H "Content-Type: application/json" \
		-d '{"item_id":"item-003","quantity":1,"user_id":"test-user","idempotency_key":"test-'$$(date +%s)'"}' | jq

metrics: ## View Prometheus metrics
	@curl -s http://localhost:9091/metrics | grep -E "(reservation|stock|saga)"

deps: ## Download Go dependencies
	go mod download
	go mod tidy

fmt: ## Format Go code
	go fmt ./...

lint: ## Run linter
	golangci-lint run || go vet ./...

.DEFAULT_GOAL := help
