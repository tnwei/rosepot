TOKEN := $(shell openssl rand -hex 32)

build:
	docker build -t rosepot:dev .

# Creates a randomly generated token and prints it for local testing
devup:
	@echo "Token: $(TOKEN)"
	@echo "URL:   http://localhost:8888/lab?token=$(TOKEN)"
	@echo ""
	docker run --rm \
		--cap-add=NET_ADMIN \
		-p 8888:8888 \
		-e JUPYTER_TOKEN=$(TOKEN) \
		--name rosepot-test \
		rosepot:dev

devtest:
	bash test.sh

.PHONY: build devup devtest
