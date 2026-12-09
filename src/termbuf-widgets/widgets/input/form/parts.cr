require "../../../message"
require "../../../router"
require "../../../widget"
require "../../field"
require "../../panel"
require "../../scrollable"
require "../../scrollbar"
require "../interactive"

module TermBuf::Widgets
  class Form < Widget
    # The field behind a `text` row. It is a `Field` that can be disabled and
    # that says when its text changes.
    class TextInput < Field
      # The text changed under the keyboard or a paste.
      struct Edited < Message
        # Which field it was.
        getter field : TextInput

        # What it now holds.
        getter text : String

        def initialize(@field : TextInput, @text : String)
        end
      end

      # Whether the field refuses the keyboard. It is still drawn, dimmed.
      layout_property? disabled : Bool = false

      # What the field is drawn in while it is disabled.
      property disabled_style : Style = Style::DEFAULT.faint

      # Focus lands here unless the field is disabled.
      def focusable? : Bool
        !@disabled
      end

      # A disabled field takes nothing as text.
      def takes_text?(key : Key) : Bool
        !@disabled && super
      end

      # Does what *key* means to the editor. An accepted line stays in the
      # field, since the form still holds it.
      def press(key : Key) : Nil
        return if @disabled

        before = text
        outcome = @editor.handle key
        @editor.text = @editor.accepted if outcome.accepted?
        emit Edited.new(self, text) unless text == before
        announce outcome
      end

      # Takes the paste as text and says so.
      def paste(text : String) : Nil
        return if @disabled

        before = self.text
        super
        emit Edited.new(self, self.text) unless self.text == before
      end

      def style : Style?
        base = @style || Style::DEFAULT
        @disabled ? base.merge(@disabled_style) : base
      end
    end

    # The label and the input of one row, side by side or one above the other.
    #
    # Which way it runs is asked of the form at every layout, so a form that
    # is resized narrower than `Form#narrow` puts its labels above.
    class Pair < Panel
      include Interactive

      # The row this pair draws.
      getter row : Row

      # The form the row is in.
      getter form : Form

      def initialize(@form : Form, @row : Row)
        super width: Layout::Sizing.grow
      end

      def direction : Layout::Direction
        @form.labels_above? ? Layout::Direction::Column : Layout::Direction::Row
      end

      def gap : Int32
        @form.labels_above? ? 0 : 1
      end

      # The narrowest the pair can be is the narrowest it is with the label
      # above, whichever way it runs now.
      #
      # The widths are measured before the form knows its own, so a pair that
      # runs across at that point would otherwise insist on the label and the
      # input side by side, and push a narrow form wider than its parent.
      #
      # :nodoc:
      def min_size=(min_size : {Int32, Int32}) : {Int32, Int32}
        stacked = (visible_children.max_of?(&.min_width) || 0) + inset.horizontal
        super({Math.min(min_size[0], stacked), min_size[1]})
      end

      # A click on the label, or beside the input, presses the row.
      def handle(event : Event, context : Context) : Nil
        return unless event.is_a? Events::Mouse
        return context.consume if !@row.enabled? && frame.contains?(event.x, event.y)

        clicked event, context do
          @form.click @row, context
        end
      end
    end

    # The label of a row, as wide as the label column.
    #
    # Beside its input, the column is held to `Form#label_share` percent of
    # the row unless `Form#label_width` sets it, and never narrower than the
    # widest word of any label. A label wider than the column wraps onto more
    # lines. A label above its input in a form narrower than it wraps too,
    # rather than widening the form.
    class Caption < Label
      # The widest word of any label in the form, which the column is never
      # held below.
      @floor : Int32 = 0

      def initialize(text : String)
        super text, wrap: Layout::Wrap::Words
      end

      # Sets the column to *cells*, held no lower than *floor* by the share.
      def column(cells : Int32, floor : Int32) : Nil
        @floor = Math.min floor, cells
        self.width = Layout::Sizing.fixed cells
        invalidate_layout
      end

      def width : Layout::Sizing
        share = beside_share
        return @width unless share

        Layout::Sizing.fit(min: @floor, max: @width.max).with_max_percent(share)
      end

      # Beside its input under a share, the label asks for the whole column,
      # so every row's label comes out the same width.
      def intrinsic_width(policy : Unicode::WidthPolicy) : Layout::Intrinsic
        return super unless beside_share

        Layout::Intrinsic.new @floor, @width.max
      end

      # :nodoc:
      def min_size=(min_size : {Int32, Int32}) : {Int32, Int32}
        super({0, min_size[1]})
      end

      # The share the column is held to, or `nil` when the label is above its
      # input, the form sets `Form#label_width`, or it has no share.
      private def beside_share : Int32?
        pair = parent.as?(Pair)
        return unless pair && pair.direction.row?

        form = pair.form
        form.label_share unless form.label_width
      end
    end

    # The column the rows scroll in.
    #
    # It may be laid out as short as the first section header and its first
    # row, however tall the rows are, so a form with no room left scrolls
    # rather than pushing what is under it off the screen.
    class Window < Scrollable
      def initialize
        super height: Layout::Sizing.fit
        self.keymap = nil
      end

      # The rows take the keyboard. The window never does.
      def focusable? : Bool
        false
      end

      # :nodoc:
      def min_size=(min_size : {Int32, Int32}) : {Int32, Int32}
        super({min_size[0], Math.min(min_size[1], floor)})
      end

      # Rows down to the end of the first row, which is as short as the window
      # is allowed to be.
      def floor : Int32
        rows = 0
        visible_children.each do |child|
          rows += child.rect.height
          return rows if child.is_a? Pair
        end

        rows
      end

      # Where *widget* starts, in rows from the top of the content, or `nil`
      # for one that is not in the window.
      def top_of(widget : Widget) : Int32?
        offset_of(widget).try &.[1]
      end

      # Moves the window as little as it takes to show *widget* with *margin*
      # rows of what is around it.
      def bring(widget : Widget, margin : Scrolls::Margin) : Nil
        top = top_of widget
        return unless top

        keep = margin.rows_for viewport_size[1]
        reveal 0, top - keep, 1, widget.rect.height + keep * 2
      end
    end

    # A scrollbar that draws only while the rows are taller than the window.
    # It keeps its column either way, so the rows do not move sideways when
    # it appears.
    class Bar < Scrollbar
      def draw(view : View) : Nil
        held = target
        return unless held && held.content_size[1] > held.viewport_size[1]

        super
      end
    end

    # The lines under the window that show the help of the focused row,
    # wrapped to the width, and its note under that.
    #
    # It is as tall as the longest help and note of any row at its width, so
    # the window does not move as the keyboard does. A parent with less room
    # cuts it at the bottom.
    class HelpLine < Widget
      # The form whose rows it describes.
      property form : Form? = nil

      def initialize
        @width = Layout::Sizing.grow
        @height = Layout::Sizing.fit min: 1
      end

      def intrinsic_width(policy : Unicode::WidthPolicy) : Layout::Intrinsic
        Layout::Intrinsic.new 0, 0
      end

      def height_for_width(width : Int32, policy : Unicode::WidthPolicy) : Int32
        rows = @form.try(&.rows) || [] of Row
        tallest = rows.max_of? do |row|
          lines(row.help, width, policy).size + lines(row.note, width, policy).size
        end

        Math.max 1, tallest || 0
      end

      def draw(view : View) : Nil
        return if view.width <= 0 || view.height <= 0

        owner = @form
        row = owner.try &.focused_row
        return unless owner && row

        top = write view, 0, row.help, owner.help_style
        write view, top, row.note, owner.note_style
      end

      # Writes *text* wrapped to the view from *top* down, and answers the row
      # after the last one written.
      private def write(view : View, top : Int32, text : String?, style : Style) : Int32
        lines(text, view.width, view.policy).each do |line|
          return top if top >= view.height

          view.write 0, top, Unicode.truncate(line, view.width, view.policy), style
          top += 1
        end

        top
      end

      # *text* broken into lines at word boundaries to fit *width*, or none
      # for no text.
      private def lines(text : String?, width : Int32, policy : Unicode::WidthPolicy) : Array(String)
        return [] of String if text.nil? || text.empty?

        measured = Layout::TextMeasure.measure text, policy
        Layout::TextMeasure.wrap(measured, width, Layout::Wrap::Words).map &.text(text)
      end
    end
  end
end
