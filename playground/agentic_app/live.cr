require "./expenses"

module Expenses
  # The state of one expense, kept live in the page: every change the book makes is broadcast on the expense's topic,
  # and each open page's component re-renders. The page signs which expense it shows into the component's session,
  # so a browser cannot ask for another one.
  class Status < Azu::Spark::Component
    mountable

    state label : String = "unknown"
    state category : String = ""

    def mount(socket : Azu::Spark::Socket, params : Azu::Spark::Params) : Nil
      id = socket.session["expense"]?.try(&.to_i64?) || return
      Expenses.book.find(id).try { |expense| show(expense) }
      socket.subscribe(Expenses.topic(id))
    end

    def handle_info(message : Azu::PubSub::Message, socket : Azu::Spark::Socket) : Nil
      view = JSON.parse(message.payload)
      self.label = view["state"].as_s
      self.category = view["category"]?.try(&.as_s?) || ""
    end

    private def show(expense : Expense) : Nil
      self.label = expense.state.to_s.downcase
      self.category = expense.category || ""
    end

    def render
      div class: "status" do
        strong label, id: "state"
        span category, id: "category"
      end
    end
  end

  def self.topic(id : Int64) : String
    "expense:#{id}"
  end

  # Broadcasts every change of the book (what `ExpenseView` says, no more) to the expense's topic.
  def self.live! : Nil
    book.on_change = ->(expense : Expense) do
      Azu::PubSub.broadcast(topic(expense.id), ExpenseView.new(expense).to_json)
      nil
    end
  end

  struct Page
    include Azu::Response

    def initialize(@expense : Expense)
    end

    def render
      <<-HTML
      <!doctype html>
      <html lang="en">
      <head>
        <meta charset="utf-8">
        <title>Expense #{@expense.id}</title>
        #{Azu::Spark.script_tag}
      </head>
      <body>
        <h1>Expense #{@expense.id}: #{HTML.escape(@expense.description)}</h1>
        #{Azu::Spark.render(Status, session: {"expense" => @expense.id.to_s})}
      </body>
      </html>
      HTML
    end
  end

  struct PageEndpoint
    include Azu::Endpoint(ExpenseRequest, Page)

    get "/expenses/:id"
    humans_only!

    def call : Page
      content_type "text/html; charset=utf-8"
      Page.new(Expenses.visible!(expense_request.id, principal!))
    end
  end
end
