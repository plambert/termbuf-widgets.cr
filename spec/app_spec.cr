require "./spec_helper"

Spectator.describe TermBuf::Widgets::App do
  alias Box = Fixtures::Box
  alias Label = TermBuf::Widgets::Label

  describe "#frame" do
    it "lays out, draws, and answers where the cursor goes" do
      root = Box.new
      root.padding = Layout::Padding.new 1, 0, 0, 2
      field = Box.sized 4, 1
      field.cursor = {2, 0}
      field.focusable = true
      root.add field

      app = Fixtures::TestApp.new root, 10, 3
      app.focus.focus field

      expect(app.frame).to eq({4, 1})
      expect(app.cursor).to eq({4, 1})
    end

    it "hides the cursor when nothing is focused" do
      app = Fixtures::TestApp.new Label.new("hi"), 6, 2
      expect(app.frame).to be_nil
    end

    it "hides the cursor when the focused widget does not want it" do
      root = Box.new
      plain = Box.sized 2, 1
      plain.focusable = true
      root.add plain

      app = Fixtures::TestApp.new root, 6, 2
      app.focus.focus plain

      expect(app.frame).to be_nil
    end

    it "hides the cursor when the focused widget is hidden" do
      root = Box.new
      field = Box.sized 4, 1
      field.cursor = {0, 0}
      field.focusable = true
      root.add field

      app = Fixtures::TestApp.new root, 6, 2
      app.focus.focus field
      field.hidden = true

      expect(app.frame).to be_nil
    end

    it "draws what the tree holds" do
      root = Box.new
      root.add Label.new("one"), Label.new("two")

      app = Fixtures::TestApp.new root, 6, 3
      expect(Fixtures.frame(app)).to eq ["one", "two", ""]
    end

    it "hands the cursor to whoever is painting" do
      root = Box.new
      field = Box.sized 3, 1
      field.cursor = {1, 0}
      field.focusable = true
      root.add field

      app = Fixtures::TestApp.new root, 6, 2
      app.focus.focus field

      seen = [] of {Int32, Int32}?
      app.frame { |spot| seen << spot }

      expect(seen).to eq [{1, 0}]
    end
  end

  describe "#before_frame" do
    it "runs once per frame, for both overloads" do
      app = Fixtures::TestApp.new Label.new("hi"), 6, 2
      calls = 0
      app.before_frame = -> { calls += 1; nil }

      app.frame
      expect(calls).to eq 1

      app.frame { }
      expect(calls).to eq 2
    end

    it "runs before layout and drawing" do
      root = Box.new
      leaf = Fixtures::Recorder.new Box::Intrinsic.exact(2), 1
      root.add leaf

      app = Fixtures::TestApp.new root, 6, 2
      app.before_frame = -> { leaf.log << "hook"; nil }
      app.frame

      expect(leaf.log.first).to eq "hook"
      expect(leaf.log).to contain "layout", "draw"
    end

    it "shows what it changed in the same frame" do
      label = Label.new "old"
      app = Fixtures::TestApp.new label, 6, 2
      app.frame

      app.before_frame = -> { label.text = "new"; nil }
      expect(Fixtures.frame(app)).to eq ["new", ""]
    end

    it "puts a widget it adds in the tab order of the same frame" do
      root = Box.new
      first = Box.sized 2, 1
      first.focusable = true
      root.add first

      app = Fixtures::TestApp.new root, 10, 4
      app.frame
      app.focus.focus first

      late = Box.sized 2, 1
      late.focusable = true
      app.before_frame = -> do
        root.add late unless late.parent
        nil
      end

      app.frame
      Fixtures.press app, "Tab"

      expect(app.focused).to be late
    end

    it "draws as before when no hook is set" do
      root = Box.new
      root.add Label.new("one"), Label.new("two")

      app = Fixtures::TestApp.new root, 6, 3
      expect(app.before_frame).to be_nil
      expect(Fixtures.frame(app)).to eq ["one", "two", ""]
    end
  end

  describe "#pump" do
    it "takes everything waiting and nothing more" do
      app = Fixtures::TestApp.new Label.new("hi"), 6, 2
      seen = [] of TermBuf::Event
      app.on_event = ->(event : TermBuf::Event) { seen << event; nil }

      app.events.send TermBuf::Events::Key.new(TermBuf::Key.character('a'), Bytes.empty)
      app.events.send TermBuf::Events::Key.new(TermBuf::Key.character('b'), Bytes.empty)

      expect(app.pump).to eq 2
      expect(app.pump).to eq 0
      expect(seen.size).to eq 2
    end

    it "answers nothing at all when the channel is empty" do
      app = Fixtures::TestApp.new Label.new("hi"), 6, 2
      expect(app.pump).to eq 0
    end
  end

  describe "the default keymap" do
    def three : {Fixtures::TestApp, Box, Box, Box}
      root = Box.new
      made = Array.new(3) do
        box = Box.sized 2, 1
        box.focusable = true
        root.add box
        box
      end

      app = Fixtures::TestApp.new root, 10, 4
      app.frame
      {app, made[0], made[1], made[2]}
    end

    it "moves the keyboard on with Tab" do
      app, _, second, _ = three
      Fixtures.press app, "Tab"

      expect(app.focused).to be second
    end

    it "moves it back with Shift+Tab" do
      app, first, _, third = three
      Fixtures.press app, "Shift+Tab"

      expect(app.focused).to be third

      Fixtures.press app, "Shift+Tab"
      expect(app.focused).not_to be first
    end

    it "does not hand the key on to whatever else is listening" do
      app, _, _, _ = three
      seen = [] of TermBuf::Event
      app.on_event = ->(event : TermBuf::Event) { seen << event; nil }

      Fixtures.press app, "Tab"
      expect(seen).to be_empty
    end

    it "reaches a widget added since the last frame" do
      app, _, _, _ = three
      late = Box.sized 2, 1
      late.focusable = true
      app.root.add late

      app.frame
      Fixtures.press app, "Shift+Tab"

      expect(app.focused).to be late
    end
  end

  describe "messages" do
    it "delivers one emitted by a handler in the same pump" do
      root = Box.new
      leaf = Box.sized 2, 1
      leaf.focusable = true
      root.add leaf

      app = Fixtures::TestApp.new root, 10, 4
      app.frame

      leaf.on_handle = ->(event : TermBuf::Event, _context : TermBuf::Widgets::Context) do
        leaf.emit Fixtures::Said.new("pressed") if event.is_a? TermBuf::Events::Key
        nil
      end

      Fixtures.press app, "a"
      expect(root.seen.map(&.class)).to eq [TermBuf::Events::Key, Fixtures::Said]
    end
  end

  describe "a resize" do
    it "marks the tree dirty and lays it out at the new size" do
      root = Box.new
      label = Label.new "one two three"
      label.width = Sizing.grow
      root.add label

      app = Fixtures::TestApp.new root, 13, 4
      app.frame
      expect(label.rect.height).to eq 1
      expect(app.tree.dirty?).to be_false

      app.resized 7, 4
      app.pump

      expect(app.tree.dirty?).to be_true
      expect(Fixtures.frame(app)).to eq ["one two", "three", "", ""]
      expect(label.rect.height).to eq 2
    end

    it "leaves the tree alone when the size did not change" do
      app = Fixtures::TestApp.new Label.new("hi"), 6, 2
      app.frame

      app.resize TermBuf::Rect.full(6, 2)
      expect(app.tree.dirty?).to be_false
    end
  end
  describe "timers" do
    # An application whose clock hands out nonces in order, and what it armed.
    def clocked : {Fixtures::TestApp, Array(Time::Span), Array(UInt64)}
      armed = [] of Time::Span
      cancelled = [] of UInt64
      app = Fixtures::TestApp.new Label.new("hi"), 6, 2
      app.after = ->(span : Time::Span) { armed << span; armed.size.to_u64 }
      app.cancel = ->(nonce : UInt64) { cancelled << nonce; nil }

      {app, armed, cancelled}
    end

    it "arms nothing at all without a clock" do
      app = Fixtures::TestApp.new Label.new("hi"), 6, 2
      fired = false

      expect(app.after(1.second) { fired = true; nil }).to be_nil
      expect(fired).to be_false
    end

    it "arms one and runs it when the tick arrives" do
      app, armed, _cancelled = clocked
      fired = 0
      nonce = app.after(2.seconds) { fired += 1; nil }

      expect(armed).to eq [2.seconds]
      expect(nonce).to eq 1_u64

      app.events.send TermBuf::Events::Timer.new(1_u64)
      app.pump

      expect(fired).to eq 1
    end

    it "runs it once and no more" do
      app, _armed, _cancelled = clocked
      fired = 0
      app.after(2.seconds) { fired += 1; nil }

      2.times do
        app.events.send TermBuf::Events::Timer.new(1_u64)
        app.pump
      end

      expect(fired).to eq 1
    end

    it "withdraws one, and tells the clock" do
      app, _armed, cancelled = clocked
      fired = false
      app.after(2.seconds) { fired = true; nil }
      app.cancel 1_u64

      expect(cancelled).to eq [1_u64]

      app.events.send TermBuf::Events::Timer.new(1_u64)
      app.pump

      expect(fired).to be_false
    end

    it "leaves a tick nobody armed to the application" do
      app, _armed, _cancelled = clocked
      seen = [] of TermBuf::Event
      app.on_event = ->(event : TermBuf::Event) { seen << event; nil }

      app.events.send TermBuf::Events::Timer.new(9_u64)
      app.pump

      expect(seen.map &.class).to eq [TermBuf::Events::Timer]
    end
  end

  describe "#keymap=" do
    it "puts the new map under the application and its base scope" do
      app = Fixtures::TestApp.new Label.new("hi"), 6, 2
      extra = TermBuf::Widgets::Bindings.build do |map|
        map.bind Key.parse("F5"), "refresh",
          ->(_context : TermBuf::Widgets::Context) { }
      end

      app.keymap = app.keymap.merge extra

      expect(app.keymap.bindings.map &.to_s).to eq ["Tab", "Shift+Tab", "F5"]
      expect(app.focus.scopes.first.keymap).to be app.keymap
    end
  end
end

module Fixtures
  # A box that writes down when the tree measures it and when it draws.
  class Recorder < Box
    getter log = [] of String

    def height_for_width(width : Int32, policy : TermBuf::Unicode::WidthPolicy) : Int32
      @log << "layout"
      super
    end

    def draw(view : TermBuf::View) : Nil
      @log << "draw"
      super
    end
  end
end
