# The app of spec/browser/storage_upload.cjs: a form and a Spark component whose files go up by azu_storage.js, with
# CSRF checks on. The rows and the files are in STORAGE_TEST_DIR.
require "sqlite3"
require "../../src/azu"
require "../../src/azu/storage/cql"

module StorageApp
  DIR = ENV["STORAGE_TEST_DIR"]
  DB  = Azu::CQL.schema(:storage_app, "sqlite3://#{DIR}/app.db?busy_timeout=5000&journal_mode=wal&foreign_keys=1") { }
  Azu::Storage.bind(DB)

  class CreateTables < CQL::Migration(20270101000000_i64)
    def change
      create_table :azu_storage_blobs do
        primary :id, Int64, auto_increment: true
        varchar :key, size: 64
        varchar :filename, size: 255
        varchar :content_type, size: 255
        json :metadata
        varchar :service_name, size: 64
        bigint :byte_size
        varchar :checksum, size: 64
        timestamp :created_at
      end
    end
  end

  # What came with a form: the name, size and checksum of each file, read from the service.
  def self.kept(ids : Array(String)) : String
    ids.map do |id|
      blob = Azu::Storage::Blob.find_signed!(id)
      content = IO::Memory.new
      blob.service.download(blob.key) { |chunk| content.write(chunk) }
      "#{blob.filename} #{content.size} #{Azu::Storage.checksum(content.to_slice)}"
    end.join("; ")
  end

  struct Page
    include Azu::Response

    def initialize(@body : String, @head : String = "")
    end

    def render
      %(<!doctype html><html><head>#{@head}<script src="/files/azu_storage.js" defer></script></head><body>#{@body}</body></html>)
    end
  end

  struct DirectUploadEndpoint
    include Azu::Endpoint(Azu::Storage::DirectUploadRequest, Azu::Storage::DirectUploadResponse)
    post "/direct_uploads"

    def call : Azu::Storage::DirectUploadResponse
      status 201
      Azu::Storage.direct_upload!(direct_upload_request, max_size: 50 * 1024 * 1024, content_types: ["text/plain", "video/mp4"])
    end
  end

  struct FormEndpoint
    include Azu::Endpoint(Azu::Request, Page)
    get "/"

    def call : Page
      content_type "text/html"
      Page.new(<<-HTML)
        <form action="/notes" method="post" enctype="multipart/form-data">#{Azu::Handler::CSRF.tag(context)}
          <input type="file" name="files" multiple required data-direct-upload="/direct_uploads">
          <button name="button" value="pressed">Save</button>
        </form>
        HTML
    end
  end

  struct NotesEndpoint
    include Azu::Endpoint(Azu::Request, Page)
    post "/notes"

    def call : Page
      content_type "text/html"
      Page.new(%(<p id="kept">#{HTML.escape(StorageApp.kept(params.form.fetch_all("files")))}</p><p id="button">#{params["button"]?}</p><p id="sent">#{params.files.size}</p>))
    end
  end

  class Uploader < Azu::Spark::Component
    mountable
    state saved : String = ""
    state times : Int32 = 0

    event def save(file : String) : Nil
      self.times += 1
      self.saved = StorageApp.kept([file])
    end

    def render
      div do
        form **spark_submit(:save) do
          input type: "file", name: "file", id: "spark-file", "data-direct-upload": "/direct_uploads"
          button "Save", id: "spark-save"
        end
        para "#{times}: #{saved}", id: "spark-saved"
      end
    end
  end

  struct SparkEndpoint
    include Azu::Endpoint(Azu::Request, Page)
    get "/spark"

    def call : Page
      content_type "text/html"
      Page.new(Azu::Spark.render(Uploader).to_s, "#{Azu::Handler::CSRF.metatag(context)}#{Azu::Spark.script_tag}")
    end
  end
end

StorageApp::DB.build
StorageApp::CreateTables.new(StorageApp::DB).change

app = Azu::App.default
app.config.host = ENV.fetch("HOST", "127.0.0.1")
app.config.port = ENV["PORT"].to_i
app.config.storage.service = Azu::Storage::Service::Disk.new(File.join(StorageApp::DIR, "files"))
Azu::Spark.install
app.routes { mount Azu::Storage.app, at: "/files" }
app.start [Azu::Handler::Rescuer.new, Azu::Handler::CSRF.default] of HTTP::Handler
