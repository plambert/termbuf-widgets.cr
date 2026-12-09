require "../../spec_helper"
require "./overlay_harness_spec"

# A dialog that writes down the messages that reach it. A message from inside
# a modal dialog stops at the dialog, which is the root of its focus scope.
class RecordingDialog < TermBuf::Widgets::Dialog
  getter heard = [] of TermBuf::Event

  def handle(event : TermBuf::Event, context : TermBuf::Widgets::Context) : Nil
    @heard << event if event.is_a? TermBuf::Widgets::Message
    super
  end
end

Spectator.describe TermBuf::Widgets::Dialog do
  alias Dialog = TermBuf::Widgets::Dialog
  alias Label = TermBuf::Widgets::Label
  alias Attributes = TermBuf::Attributes

  # A screen with something under the dialog, and the dialog itself.
  def staged(backdrop : Bool = true, modal : Bool = true,
             actions : Enumerable(String) = {"Yes", "No"}) : {Fixtures::Ground, Dialog}
    ground = Fixtures::Ground.new
    dialog = Dialog.new "question", body: Label.new("go on?"), actions: actions,
      backdrop: backdrop, modal: modal
    {ground, dialog}
  end

  describe "opening" do
    it "puts itself in the tree it is opened on" do
      ground, dialog = staged
      dialog.open ground.app

      expect(dialog.parent).to be ground.root
      expect(dialog.open?).to be_true
    end

    it "puts the keyboard on the default action" do
      ground, dialog = staged
      dialog.open ground.app

      expect(ground.app.focused).to be dialog.buttons.first
    end

    it "puts it on another action when the default says so" do
      ground, dialog = staged
      dialog.default_action = 1
      dialog.open ground.app

      expect(ground.app.focused).to be dialog.buttons[1]
    end

    it "draws itself over what is under it" do
      ground, dialog = staged
      dialog.open ground.app

      expect(ground.lines.any?(&.includes?("question"))).to be_true
      expect(ground.lines.any?(&.includes?("Yes"))).to be_true
    end

    it "is nowhere on the screen before it is opened" do
      ground, dialog = staged
      ground.root.add dialog

      expect(ground.lines.any?(&.includes?("question"))).to be_false
    end
  end

  describe "the modal barrier" do
    it "refuses the keyboard to a widget under it" do
      ground, dialog = staged
      dialog.open ground.app

      expect(ground.app.focus.focus(ground.under)).to be_false
      expect(ground.app.focused).to be dialog.buttons.first
    end

    it "gives it back once the dialog has gone" do
      ground, dialog = staged
      dialog.open ground.app
      dialog.close

      expect(ground.app.focused).to be ground.under
      expect(ground.app.focus.focus(ground.under)).to be_true
    end

    it "keeps a key inside the dialog" do
      ground, dialog = staged
      dialog.open ground.app
      ground.under.seen.clear
      ground.press "Down"

      expect(ground.under.seen).to be_empty
    end

    it "keeps a click off what is behind it" do
      ground, dialog = staged
      dialog.open ground.app
      ground.under.seen.clear
      ground.click 0, 0

      expect(ground.under.seen).to be_empty
    end

    it "lets a click through once it has gone" do
      ground, dialog = staged
      dialog.open ground.app
      dialog.close
      ground.under.seen.clear
      ground.click 0, 0

      expect(ground.under.seen).not_to be_empty
    end
  end

  describe "answering it" do
    it "closes on Escape, saying nothing was chosen" do
      ground, dialog = staged
      dialog.open ground.app
      ground.press "Escape"

      expect(dialog.open?).to be_false
      expect(ground.of(Dialog::Closed).map &.result).to eq [nil]
    end

    it "closes on the default action, saying which it was" do
      ground, dialog = staged
      dialog.open ground.app
      ground.press "Enter"

      expect(dialog.open?).to be_false
      expect(ground.of(Dialog::Closed).map &.result).to eq [0]
    end

    it "closes on a button pressed with the keyboard" do
      ground, dialog = staged
      dialog.open ground.app
      ground.press "Right Space"

      expect(ground.of(Dialog::Closed).map &.result).to eq [1]
    end

    it "presses the default with Enter in a plain field, leaving its text" do
      ground = Fixtures::Ground.new
      field = TermBuf::Widgets::Field.new
      dialog = Dialog.new "name", body: field, actions: {"OK", "Cancel"}
      dialog.open ground.app
      ground.app.focus.focus field
      Fixtures.type ground.app, "yakko"
      ground.press "Enter"

      expect(ground.of(Dialog::Closed).map &.result).to eq [0]
      expect(field.text).to eq "yakko"
    end

    it "leaves Enter to a text area, which breaks the line" do
      ground = Fixtures::Ground.new
      area = TermBuf::Widgets::TextArea.new "one"
      dialog = Dialog.new "notes", body: area, actions: {"OK"}
      dialog.open ground.app
      ground.app.focus.focus area
      ground.press "Enter"

      expect(dialog.open?).to be_true
      expect(area.text).to eq "one\n"
    end

    it "leaves Enter to a form's toggle row" do
      ground = Fixtures::Ground.new
      form = TermBuf::Widgets::Form.new actions: false, height: Sizing.fit
      form.toggle "on", "Switch", value: false
      dialog = Dialog.new "settings", body: form, actions: {"OK"}
      dialog.open ground.app
      form.row("on").try(&.target).try { |target| ground.app.focus.focus target }
      ground.press "Enter"

      expect(dialog.open?).to be_true
      expect(form["on"]).to eq true
    end

    it "leaves Enter to a form that submits on it" do
      ground = Fixtures::Ground.new
      form = TermBuf::Widgets::Form.new height: Sizing.fit
      field = TermBuf::Widgets::Field.new
      form.add "name", field
      dialog = RecordingDialog.new "name", body: form, actions: {"OK"}
      dialog.open ground.app
      ground.app.focus.focus field
      Fixtures.type ground.app, "yakko"
      ground.press "Enter"

      submitted = dialog.heard.compact_map &.as?(TermBuf::Widgets::Form::Submitted)
      expect(dialog.open?).to be_true
      expect(submitted.map &.values).to eq [{"name" => "yakko"}]
    end

    it "presses the default from a form's text row that does not submit on Enter" do
      ground = Fixtures::Ground.new
      form = TermBuf::Widgets::Form.new actions: false, height: Sizing.fit
      field = TermBuf::Widgets::Field.new
      form.add "name", field
      dialog = Dialog.new "name", body: form, actions: {"OK"}
      dialog.open ground.app
      ground.app.focus.focus field
      Fixtures.type ground.app, "yakko"
      ground.press "Enter"

      expect(ground.of(Dialog::Closed).map &.result).to eq [0]
      expect(field.text).to eq "yakko"
    end

    it "hides itself rather than leaving the tree" do
      ground, dialog = staged
      dialog.open ground.app
      ground.press "Escape"

      expect(dialog.parent).to be ground.root
      expect(dialog.hidden?).to be_true
      expect(ground.lines.any?(&.includes?("question"))).to be_false
    end

    it "opens again after it has been answered" do
      ground, dialog = staged
      dialog.open ground.app
      ground.press "Escape"
      dialog.open ground.app

      expect(dialog.open?).to be_true
      expect(ground.app.focused).to be dialog.buttons.first
    end
  end

  describe "the backdrop" do
    it "dims what is behind it" do
      ground, dialog = staged
      before = ground.style_at 0, 0
      dialog.open ground.app

      expect(before.attributes.faint?).to be_false
      expect(ground.style_at(0, 0).attributes.faint?).to be_true
    end

    it "leaves the characters behind it where they were" do
      ground, dialog = staged
      before = Fixtures.text_of ground.painted
      dialog.open ground.app
      after = Fixtures.text_of ground.painted

      expect(before.all? &.starts_with?(".")).to be_true
      expect(after.all? &.starts_with?(".")).to be_true
      expect(after.any? &.includes?("question")).to be_true
    end

    it "halves the colours of a cell that has any" do
      ground, dialog = staged
      ground.under.style = TermBuf::Style.new(
        foreground: TermBuf::Color.rgb(200, 120, 60),
        background: TermBuf::Color.rgb(30, 45, 80))
      dialog.open ground.app

      dimmed = ground.style_at 0, 0
      expect(dimmed.foreground.channels).to eq({100, 60, 30})
      expect(dimmed.background.channels).to eq({15, 22, 40})
      expect(dimmed.attributes.faint?).to be_false
    end

    it "leaves the dialog's own cells alone" do
      ground, dialog = staged
      dialog.open ground.app
      ground.app.frame

      inside = dialog.rect
      expect(ground.style_at(inside.x + 1, inside.y + 1).attributes.faint?).to be_false
    end

    it "leaves an overlay above it alone" do
      ground, dialog = staged
      toasts = TermBuf::Widgets::Toasts.new ground.app
      toast = toasts.show "saved", ttl: nil
      dialog.open ground.app
      ground.app.frame

      where = toast.label.rect
      expect(ground.style_at(where.x, where.y).attributes.faint?).to be_false
      expect(Fixtures.text_of(ground.painted).any? &.includes?("saved")).to be_true
    end

    it "leaves the screen alone when it was not asked for" do
      ground, dialog = staged backdrop: false
      dialog.open ground.app

      expect(ground.style_at(0, 0).attributes.faint?).to be_false
      expect(dialog.backdrop?).to be_false
    end

    it "stops dimming once the dialog has gone" do
      ground, dialog = staged
      ground.under.style = TermBuf::Style.new foreground: TermBuf::Color.rgb(200, 120, 60)
      before = ground.style_at 0, 0
      dialog.open ground.app
      dialog.close

      expect(ground.style_at(0, 0)).to eq before
    end

    it "dims with whatever the dialog was given instead" do
      ground, dialog = staged
      dialog.backdrop_blend = TermBuf::Style.blend { |_under, over| over.strike }
      dialog.open ground.app

      expect(ground.style_at(0, 0).attributes.strike?).to be_true
      expect(ground.style_at(0, 0).attributes.faint?).to be_false
    end
  end

  describe "the painting order" do
    it "puts the catcher under the dialog and the dialog over everything" do
      ground, dialog = staged
      dialog.open ground.app
      ground.app.frame

      order = ground.app.tree.roots_in_z_order
      expect(order.size).to eq 3
      expect(order[0]).to be ground.root
      expect(order[1]).to be dialog.catcher
      expect(order[2]).to be dialog
    end

    it "moves the dialog and its catcher together while it is up" do
      ground, dialog = staged
      dialog.open ground.app
      dialog.z = 500
      ground.app.frame

      expect(dialog.z).to eq 500
      expect(dialog.catcher.try(&.floating).try(&.z)).to eq 499
      expect(dialog.floating.try(&.anchor.element)).to eq Layout::AttachPoint::Center
      expect(ground.app.tree.roots_in_z_order.last(2)).to eq [dialog.catcher, dialog]
    end

    it "puts the catcher one below a z set before it opens" do
      ground, dialog = staged
      dialog.z = 50
      dialog.open ground.app

      expect(dialog.catcher.try(&.floating).try(&.z)).to eq 49
    end
  end

  describe "the helpers" do
    it "asks a question with two answers" do
      ground = Fixtures::Ground.new
      dialog = Dialog.confirm ground.app, "go on?"

      expect(dialog.buttons.map &.text).to eq %w[Yes No]
      expect(dialog.open?).to be_true
    end

    it "says something with one way out" do
      ground = Fixtures::Ground.new
      dialog = Dialog.alert ground.app, "it did not work"

      expect(dialog.buttons.map &.text).to eq %w[OK]
      expect(dialog.open?).to be_true
    end
  end
end
