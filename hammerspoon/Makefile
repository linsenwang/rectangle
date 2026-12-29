LUA ?= lua
LUAC ?= luac
PYTHON ?= python3
BENCH_LIB ?= lib
BENCHMARKS := $(wildcard benchmarks/*.lua)
SOURCES := init.lua $(wildcard lib/*.lua) $(BENCHMARKS)
TESTS := $(wildcard tests/*.lua)

.PHONY: check syntax test bench check-macos syntax-helpers test-sync test-webview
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

# 用当前回放脚本测试指定版本。相同机器、Lua 版本与输入下比较调用次数和 CPU 时间。
bench:
	@set -e; for file in $(BENCHMARKS); do $(LUA) "$$file" "$(BENCH_LIB)"; done

bin/charge-limit: bin/charge-limit.c
	/usr/bin/clang -Wall -Wextra -Werror -O2 -framework IOKit -framework CoreFoundation -o $@ $<

# 额外检查本机辅助程序的语法。不会运行、安装或覆盖任何工具。
check-macos: check syntax-helpers test-sync test-webview

test-sync:
	@$(PYTHON) -I -B tests/sync_folder.py

syntax-helpers:
	@/bin/sh -n bin/charge-access
	@$(PYTHON) -I -B -c 'import sys; p=sys.argv[1]; compile(open(p,"rb").read(),p,"exec")' lib/sync_folder.py
	@/usr/bin/clang -Wall -Wextra -Werror -fsyntax-only bin/charge-limit.c
	@/usr/bin/clang -Wall -Wextra -Werror -fobjc-arc -fsyntax-only bin/nightshift.m
	@echo "Helper syntax OK"

# macOS 可选检查：系统 WebKit 无窗口加载面板，测试消息与 DOM，不调用 Hammerspoon。
test-webview:
	@set -e; tmp=$$(mktemp -d); trap 'rm -f "$$tmp/panel"; rmdir "$$tmp"' EXIT; \
		/usr/bin/clang -fobjc-arc -Wall -Wextra -Werror -framework Cocoa -framework WebKit \
			tests/control_center_webview.m -o "$$tmp/panel"; \
		for width in 320 850; do "$$tmp/panel" "$$width"; done
