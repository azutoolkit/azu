# The app of dashboard_tools.cjs: a small project in a folder of its own, with an access rule, a flag, a task, settings and a mailbox.
#
#   crystal run spec/browser/tools_app.cr
require "file_utils"
require "sqlite3"
require "../../src/azu"
PROJECT = File.tempname("azu-tools-app")
FileUtils.mkdir_p(File.join(PROJECT, "src/initializers"))
Dir.cd(PROJECT)
File.write(".gitignore", ".env\n.env.local\n")
File.write(".env", "PAYMENT_API_KEY=sk-first\nSTORE_NAME=corner\n")
File.write(".env.example", "PAYMENT_API_KEY=\nMAILER_TOKEN=\n")
Process.run("git", ["init", "-q"])
Azu::Env.load_all
require "../../src/azu/dev"
require "../../src/azu/features"
require "../../src/azu/mailbox/cql"
require "../../src/azu/cql"

# For the mailbox. Declared first: the dashboard shows the tables of the last one.
MailDB = Azu::CQL.schema(:tools_app, "sqlite3://./app.db?busy_timeout=5000&journal_mode=wal") { }

# The tables of the catalog's diagram: a group, one that refers to itself, a tall one and one on its own.
ToolsDB = Azu::CQL.schema(:tools_db, "sqlite3://#{File.join(PROJECT, "tools.db")}") do
  table :customers do
    primary :id, Int64
    column :email, String, unique: true
    column :name, String
  end
  table :addresses do
    primary :id, Int64
    column :customer_id, Int64, unique: true
    column :street, String
    foreign_key :customer_id, references: :customers
  end
  table :sales do
    primary :id, Int64
    column :customer_id, Int64
    column :note, String, null: true
    foreign_key :customer_id, references: :customers
  end
  table :categories do
    primary :id, Int64
    column :parent_id, Int64, null: true
    column :title, String
    foreign_key :parent_id, references: :categories
  end
  table :articles do
    primary :id, Int64
    column :category_id, Int64, null: true
    {% for i in 1..16 %}
      column :detail_{{ i }}, String
    {% end %}
    foreign_key :category_id, references: :categories
  end
  table :sale_lines do
    primary :id, Int64
    column :sale_id, Int64
    column :article_id, Int64
    column :quantity, Int32
    foreign_key :sale_id, references: :sales
    foreign_key :article_id, references: :articles
  end
  table :settings do
    primary :id, Int64
    column :value, String
  end
end
ToolsDB.tables.each_value(&.create!)

module ToolsApp
  include Azu

  struct NewOrder
    include Azu::Request
    getter id : Int64 = 0_i64
    getter email : String = ""
    getter quantity : Int32 = 1
    getter note : String?
    validate email, presence: true, match: /@/
    validate quantity, gte: 2
  end

  struct Order
    include JSON::Serializable
    getter id : Int64
    getter email : String
    getter by : String?

    def initialize(@id, @email, @by)
    end
  end

  struct Orders::UpdateEndpoint
    include Azu::Endpoint(NewOrder, Azu::Response::Json(Order))

    put "/orders/:id", requires: Azu::Access.role(:clerk), summary: "Change an order"

    def call : Azu::Response::Json(Order)
      Azu::Response::Json.new(Order.new(params["id"].to_i64, new_order.email, context.principal.try(&.id)))
    end
  end

  struct ListOrders
    include Azu::Request
    getter page : Int32 = 1
  end

  struct OrderList
    include Azu::Response

    def initialize(@text : String)
    end

    def render
      @text
    end
  end

  # The orders, and a page of them for a browser.
  struct Orders::IndexEndpoint
    include Azu::Endpoint(ListOrders, OrderList)

    get "/orders", public: true

    def call : OrderList
      if params["busy"]? # a table and a host, for the catalog's map
        ToolsDB.query.from(:sales).count.first!(as: Int64)
        HTTP::Client.get("http://127.0.0.1:#{Azu::CONFIG.port}/orders")
      end
      content_type params["html"]? ? "text/html" : "application/json"
      return OrderList.new("<h1>Orders</h1>") if params["html"]?
      OrderList.new(%({"page":#{list_orders.page},"orders":[{"id":9007199254740993,"tags":[]},{"id":2,"tags":["<b>new</b>"]}]}))
    end
  end

  configure do |config|
    config.auth.enabled = true
    config.auth.roles = [:guest, :clerk]
  end

  task "orders:count", "Counts the orders", args: ["state"] { |task| task.puts "3 #{task["state"]}" }
end

# Inbound mail: "Fail" makes the mailbox raise.
module ToolsApp
  class CreateMailbox < CQL::Migration(20270102000000_i64)
    def change
      create_table :azu_inbound_emails do
        primary :id, Int64, auto_increment: true
        varchar :checksum, size: 64
        varchar :status, size: 16
        varchar :provider, size: 32
        varchar :recipient, size: 254, null: true
        varchar :mailbox, size: 255, null: true
        bigint :byte_size
        timestamp :created_at
        timestamp :updated_at
        index :checksum, unique: true
      end

      create_table :azu_inbound_email_sources do
        primary :id, Int64, auto_increment: true
        bigint :inbound_email_id
        blob :content
      end
    end
  end

  class SupportMailbox < Azu::Mailbox::Base
    def process : Nil
      raise "<b>no</b> ticket" if mail.subject == "Fail"
    end
  end
end

Azu::Mailbox.bind(MailDB)
ToolsApp::CreateMailbox.new(MailDB).change
Azu::Mailbox.routing { route "help@example.com", to: ToolsApp::SupportMailbox }

Azu::Features.define :new_checkout, description: "The checkout in one page"

# A workflow that its button takes on, a step at a time.
class DeployPanel < Azu::Dev::Panel
  class_property at = 0

  def content : Nil
    action_button "Go on", "go"
    steps = %w[pull start].map_with_index do |name, index|
      case index <=> self.class.at
      when .negative? then FlowStep.new(name, "", Status::Good, "done", [{Status::Good, "web1: <b>ok</b>"}])
      when .zero?     then FlowStep.new(name, "", Status::Idle, "started", running: true)
      else                 FlowStep.new(name, "", Status::Idle, "pending")
      end
    end
    workflow "deploy", "A deploy", steps
  end

  def perform(action : String, value : String) : String
    self.class.at += 1
    "Went on"
  end
end

Azu::Dev.panel("ship", "Ship") { DeployPanel.new }

ToolsApp.start [
  Azu::Handler::DevDashboard.new, Azu::CONFIG.performance_monitor || raise("no monitor"), Azu::Handler::Rescuer.new, Azu::Handler::Authentication.new(Azu::CONFIG),
] of HTTP::Handler
