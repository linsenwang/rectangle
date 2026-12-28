LUA ?= lua
LUAC ?= luac
SOURCES := init.lua $(wildcard lib/*.lua)
TESTS := $(wildcard tests/*.lua)

.PHONY: check syntax test
check: syntax test

syntax:
	@set -e; for file in $(SOURCES) $(TESTS); do $(LUAC) -p "$$file"; done
	@echo "Lua syntax OK"

# 各测试有独立的 hs 模拟对象和全局变量，使用独立进程运行。
test:
	@for file in $(TESTS); do \
		if output=$$($(LUA) "$$file" 2>&1); then \
			echo "PASS $$file"; \
		else \
			printf 'FAIL %s\n%s\n' "$$file" "$$output"; exit 1; \
		fi; \
	done

bin/charge-limit: bin/charge-limit.c
	/usr/bin/clang -Wall -Wextra -Werror -O2 -framework IOKit -framework CoreFoundation -o $@ $<
