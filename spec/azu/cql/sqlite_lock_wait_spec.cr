require "../../spec_helper"
require "sqlite3"
require "../../../src/azu/cql"

private def with_database(timeout : Int32, journal : String = "wal", & : DB::Database ->)
  file = File.tempname("azu_sqlite_lock", ".db")
  DB.open("sqlite3://#{file}?busy_timeout=#{timeout}&journal_mode=#{journal}") do |db|
    db.exec("CREATE TABLE notes (title TEXT, at TEXT)")
    yield db
  end
ensure
  {"", "-wal", "-shm", "-journal"}.each { |suffix| File.delete?("#{file}#{suffix}") }
end

# Holds the write lock for *span* in another fiber; returns once it is taken.
private def hold_lock(db : DB::Database, span : Time::Span) : Channel(Nil)
  held, done = Channel(Nil).new, Channel(Nil).new(1)
  spawn do
    db.transaction do |tx|
      tx.connection.exec("INSERT INTO notes (title) VALUES ('holder')")
      held.send(nil)
      sleep span
    end
    done.send(nil)
  end
  held.receive
  done
end

describe "waiting for SQLite's lock" do
  {"wal", "delete"}.each do |journal|
    it "lets the other fibers run, so the holder commits and the write succeeds (#{journal})" do
      with_database(5000, journal) do |db|
        ticks = 0
        done = hold_lock(db, 100.milliseconds)
        spawn { 20.times { sleep 5.milliseconds; ticks += 1 } }

        db.exec("INSERT INTO notes (title) VALUES (?)", "waiter")
        ticks.should be > 5
        done.receive
        db.query_all("SELECT title FROM notes", as: String).should eq ["holder", "waiter"]
      end
    end
  end

  it "waits for a statement that writes and returns rows, and keeps its arguments" do
    with_database(5000) do |db|
      done = hold_lock(db, 50.milliseconds)
      spawn { 10.times { GC.collect; sleep 5.milliseconds } }
      at = Time.utc(2026, 1, 2, 3, 4, 5)
      db.query_one("INSERT INTO notes (title, at) VALUES (?, ?) RETURNING title, at", "waiter", at, as: {String, Time}).should eq({"waiter", at})
      done.receive
      db.scalar("SELECT COUNT(*) FROM notes").should eq 2
    end
  end

  it "gives up after busy_timeout" do
    with_database(60) do |db|
      done = hold_lock(db, 400.milliseconds)
      waited = Time.measure do
        expect_raises(SQLite3::Exception, "database is locked") { db.exec("INSERT INTO notes (title) VALUES ('waiter')") }
      end
      waited.should be_close(60.milliseconds, 150.milliseconds)
      done.receive
    end
  end

  it "does not wait without a busy_timeout, nor for a transaction whose snapshot is old" do
    with_database(0) do |db|
      done = hold_lock(db, 50.milliseconds)
      expect_raises(SQLite3::Exception, "database is locked") { db.exec("INSERT INTO notes (title) VALUES ('waiter')") }
      done.receive
    end
    with_database(2000) do |db|
      db.transaction do |tx|
        tx.connection.scalar("SELECT COUNT(*) FROM notes")
        db.exec("INSERT INTO notes (title) VALUES ('other')")
        Time.measure do
          expect_raises(SQLite3::Exception) { tx.connection.exec("INSERT INTO notes (title) VALUES ('stale')") }
        end.should be < 500.milliseconds
      end
    end
  end
end
