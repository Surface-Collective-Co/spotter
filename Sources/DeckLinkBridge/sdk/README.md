Blackmagic Design's DeckLink API headers (version 12.0), taken unchanged from OBS Studio's copy
(github.com/obsproject/obs-studio, plugins/decklink/mac/decklink-sdk). Each file carries Blackmagic's
license, which allows using and redistributing them. They describe the DeckLink driver that Blackmagic
Desktop Video installs. `../DeckLinkBridge.cpp` loads that driver only when Spotter first asks for it,
so Spotter works on Macs without it. `Tests/FakeDeckLink` is a pretend driver built from the same
headers (`scripts/fake-decklink.sh`), for testing on a Mac with no card.
