.PHONY: app universal run test install clean

app:
	./scripts/build_app.sh

universal:
	UNIVERSAL=1 ./scripts/build_app.sh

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
