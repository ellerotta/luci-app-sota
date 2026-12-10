BIN := sota-nl
FLAGS := -trimpath -ldflags "-s -w"

all: $(BIN)-arm_v7 $(BIN)-arm64 $(BIN)-amd64 $(BIN)-mipsle

$(BIN)-arm_v7:
	CGO_ENABLED=0 GOOS=linux GOARCH=arm GOARM=7 go build $(FLAGS) -o $@ .
$(BIN)-arm64:
	CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build $(FLAGS) -o $@ .
$(BIN)-amd64:
	CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build $(FLAGS) -o $@ .
$(BIN)-mipsle:
	CGO_ENABLED=0 GOOS=linux GOARCH=mipsle GOMIPS=softfloat go build $(FLAGS) -o $@ .

test:
	go test ./...

clean:
	rm -f $(BIN)-*

.PHONY: all test clean
