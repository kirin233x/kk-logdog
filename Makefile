.PHONY: tools app universal dmg run test install clean

# 从源码构建内置的 libimobiledevice 工具（静态、通用二进制，约 5~10 分钟，只需一次）
tools:
	./scripts/build_tools.sh

app:
	./scripts/build_app.sh

universal:
	UNIVERSAL=1 ./scripts/build_app.sh

# 完整发布包：内置工具 + 通用 App + DMG
dmg:
	@test -x build/tools/Helpers/idevicesyslog || ./scripts/build_tools.sh
	UNIVERSAL=1 ./scripts/build_app.sh
	./scripts/make_dmg.sh

run:
	swift run -c release KKLogDog

test:
	swift test

install: app
	rm -rf /Applications/KKLogDog.app
	cp -R build/KKLogDog.app /Applications/
	@echo "已安装到 /Applications/KKLogDog.app"

clean:
	rm -rf .build build
