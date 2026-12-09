require "./focus"
require "./keymap/matcher"
require "./message"
require "./widget"

module TermBuf::Widgets
  # What a key binding does when it fires.
  alias Action = Proc(Context, Nil)

  # A keymap of those, which is what a widget and a focus scope each carry.
  alias Bindings = Keymap(Action)

  # An event aimed at a place on the screen rather than at whatever has the
  # keyboard.
  #
  # Any event that includes this is routed by position: the router asks
  # `Layout::Tree#hit` what is under the point and starts the chain there.
  # `TermBuf::Input::Events::Mouse` includes it, reopened at the foot of this
  # file, and an application's own event can as well.
  module Positioned
    # Column the event happened at, in buffer coordinates.
    abstract def x : Int32

    # Row it happened at.
    abstract def y : Int32
  end

  # What a handler is told about the event it is answering, and how it says it
  # answered.
  #
  # A widget that reacts to an event without calling `#consume` lets it carry
  # on to its parent, which is what a panel highlighting itself on a key it
  # does not otherwise care about wants.
  class Context
    # The router doing the dispatch, and the way to the focus stack and the
    # tree.
    getter router : Router

    # What is being answered.
    getter event : Event

    # The widget the chain started at, which is not the widget being asked.
    getter target : Widget?

    # The widget being asked, which walks up the chain as the dispatch does.
    property widget : Widget?

    # Whether anything has claimed the event.
    getter? consumed : Bool = false

    # Whether the binding answering the event gave it back. See `#decline`.
    getter? declined : Bool = false

    def initialize(@router : Router, @event : Event, @target : Widget? = nil)
    end

    # Claims the event, which stops the walk.
    def consume : Nil
      @consumed = true
    end

    # Gives a key back from inside a binding's action. The key then goes on to
    # each widget's `Widget#handle`, as though nothing had been bound to it.
    #
    # A catch-all binding, such as a dialog's default key, calls this when the
    # widget with the keyboard has a use of its own for the key. See
    # `Widget#claims_key?`.
    def decline : Nil
      @consumed = false
      @declined = true
    end

    # Sends every positioned event to *widget* until it lets go, which is what
    # a drag needs: the pointer leaves the thing being dragged almost at once.
    def capture(widget : Widget) : Nil
      @router.captured = widget
    end

    # Ends a capture.
    def release : Nil
      @router.captured = nil
    end

    # Where the keyboard is.
    def focus : Focus::Stack
      @router.focus
    end

    # The tree being dispatched into.
    def tree : Layout::Tree
      @router.tree
    end
  end

  # Where an event goes, and who gets a say in it.
  #
  # A key goes to whatever has the keyboard, a positioned event to whatever is
  # under the point, and a message to whatever contains the widget that sent
  # it. From there the event walks up through the parents until something
  # claims it or it reaches the top scope's root, which is where a modal stops
  # it.
  #
  # Bindings come first, all of them at once. The chain's keymaps go to one
  # `Keymap::Matcher`, innermost first, because a multi-key binding is only a
  # sequence if the same matcher sees every key of it: feeding one keymap per
  # hop would throw away the prefix between hops. Whatever the matcher does not
  # claim is offered to each widget's `Widget#handle` in turn.
  #
  # Typed text is the exception. When the focused widget's
  # `Widget#takes_text?` says yes to a key, the key skips every binding and
  # goes straight to `Widget#handle`, so a `q` bound to quit on the
  # application still types a `q` into a field. A sequence already under way
  # keeps its claim on the next key. Keys with `Ctrl`, `Alt` or `Super` held
  # are never text, so a binding on one of those fires as usual.
  class Router
    include Mailbox

    # The tree being dispatched into.
    getter tree : Layout::Tree

    # Where the keyboard is.
    getter focus : Focus::Stack

    # The state between the keys of a multi-key binding. One per router, reset
    # whenever the keyboard moves: half a sequence typed at one widget means
    # nothing at the next.
    getter matcher = Keymap::Matcher.new

    # Messages emitted since the last drain, in the order they were sent.
    getter pending = [] of Post

    # The widget every positioned event goes to while it is dragging,
    # wherever the pointer has got to, or `nil` when nothing is.
    #
    # A drag without this lasts until the pointer leaves the thing being
    # dragged, which for a one-cell scrollbar thumb is immediately. Set it
    # through `Context#capture`.
    property captured : Widget? = nil

    @last_focus : Widget? = nil

    def initialize(@tree : Layout::Tree, @focus : Focus::Stack)
      @tree.root.mailbox = self
    end

    # Sends *event* into the tree, answering whether anything claimed it.
    #
    # *from* is the widget a message came from; the chain starts at its parent,
    # so a widget never answers its own message.
    def dispatch(event : Event, from : Widget? = nil) : Bool
      chain = chain_from start_of(event, from)
      context = Context.new self, event, chain.first?

      return true if !typed?(event, chain) && fired?(event, chain, context)

      chain.each do |widget|
        context.widget = widget
        widget.handle event, context
        break if context.consumed?
      end

      context.consumed?
    end

    # Every binding the current chain would answer, innermost first, each with
    # the widget it came from. `nil` for one that came from the focus scope
    # rather than from a widget. What a help overlay lists.
    def active_bindings(from : Widget? = nil) : Array({Keymap::Binding(Action), Widget?})
      found = [] of {Keymap::Binding(Action), Widget?}

      chain_from(from || @focus.current).each do |widget|
        keymap = widget.keymap
        next unless keymap

        keymap.bindings.each { |binding| found << {binding, widget.as(Widget?)} }
      end

      if scoped = @focus.top.keymap
        scoped.bindings.each { |binding| found << {binding, nil.as(Widget?)} }
      end

      found
    end

    # Takes a message from *source*. See `Widget#emit`.
    def post(message : Message, source : Widget) : Nil
      @pending << Post.new(message, source)
    end

    # How many times `#drain` goes round for the messages its own handlers
    # emit.
    PASSES = 8

    # Delivers everything emitted since the last drain, answering how many that
    # was.
    #
    # A message emitted by a handler running here is delivered in the same
    # drain, so a widget that answers another's message is heard on the same
    # key. The drain stops after `PASSES` rounds, and whatever is still
    # pending waits for the next one, so a pair of widgets answering each
    # other cannot spin a frame.
    def drain : Int32
      delivered = 0

      PASSES.times do
        break if @pending.empty?

        posts = @pending.dup
        @pending.clear
        posts.each { |post| dispatch post.message, post.source }
        delivered += posts.size
      end

      delivered
    end

    # The widgets that get a say, *node* first, up to and including the top
    # scope's root.
    private def chain_from(node : Widget?) : Array(Widget)
      chain = [] of Widget
      barrier = @focus.top.root

      while node
        chain << node
        break if node.same? barrier

        node = node.parent
      end

      chain
    end

    # Where the chain starts.
    private def start_of(event : Event, from : Widget?) : Widget?
      return from.try(&.parent) if event.is_a? Message
      return positioned_start event if event.is_a? Positioned

      @focus.current
    end

    # Whatever is dragging, or whatever is under the pointer. A capture held by
    # a widget that has since left the tree is dropped rather than followed.
    private def positioned_start(event : Positioned) : Widget?
      held = @captured
      if held
        return held if @tree.holds?(held) && !held.hidden?

        @captured = nil
      end

      @tree.hit event.x, event.y
    end

    # Whether *event* is a key the focused widget takes as text, which goes to
    # `Widget#handle` without any binding being asked.
    private def typed?(event : Event, chain : Array(Widget)) : Bool
      return false unless event.is_a? Events::Key

      reset_on_focus_change
      return false unless @matcher.pending.empty?

      chain.first?.try(&.takes_text?(event.key)) || false
    end

    # Whether a binding claimed the key and kept it. Also true while the matcher is holding
    # the first keys of a sequence, since those belong to the binding rather
    # than to whatever the widget does with ordinary input.
    private def fired?(event : Event, chain : Array(Widget), context : Context) : Bool
      return false unless event.is_a? Events::Key

      reset_on_focus_change
      result = @matcher.feed event.key, maps_for(chain)
      return true if result.pending?

      binding = result.binding
      return false unless binding

      context.consume
      binding.action.call context
      !context.declined?
    end

    # The keymaps in scope, innermost first, the focus scope's last.
    private def maps_for(chain : Array(Widget)) : Array(Bindings)
      maps = [] of Bindings
      chain.each { |widget| widget.keymap.try { |keymap| maps << keymap } }
      @focus.top.keymap.try { |keymap| maps << keymap }
      maps
    end

    # Half a sequence typed at one widget means nothing at the next.
    private def reset_on_focus_change : Nil
      held = @focus.current
      return if same_widget? held, @last_focus

      @matcher.reset
      @last_focus = held
    end

    # Whether two nilable widgets are the same object. `Reference#same?` takes
    # a reference or nothing, not a union of the two, so the narrowing happens
    # here rather than at every call site.
    private def same_widget?(one : Widget?, other : Widget?) : Bool
      return other.nil? if one.nil?
      return false unless other

      one.same? other
    end
  end
end

# A mouse event carries a column and a row, so it is aimed at a place rather
# than at whatever has the keyboard.
#
# The event is `termbuf-input`'s and stays there; this says that it is one of
# the things `TermBuf::Widgets::Router` routes by hit test. Reopening it here
# rather than asking the input shard to know about a layout is what keeps the
# dependency pointing one way.
struct TermBuf::Input::Events::Mouse
  include TermBuf::Widgets::Positioned
end
