require "../spec_helper"

private def problem(sql : String, dialect = "sqlite") : {String, Int32?}?
  Azu::SQLCheck.new(sql, dialect).problem.try { |found| {found.message, found.offset} }
end

private def write?(sql : String, dialect = "sqlite") : Bool
  !Azu::SQLCheck.new(sql, dialect).write_problem.nil?
end

describe Azu::SQLCheck do
  it "takes one statement that reads" do
    {
      "SELECT 1", " select * from users ; ", "WITH x AS (SELECT 1) SELECT * FROM x", "EXPLAIN SELECT 1",
      "SELECT * FROM posts WHERE title = 'it''s; delete me'", %(SELECT "delete", t.lock FROM t), "SELECT replace(a, 'x', 'y') FROM t",
      "SELECT updated_at FROM posts",
    }.each { |sql| problem(sql).should be_nil }
  end

  it "says what is wrong, and where" do
    problem("").should eq({"Write a statement first", nil})
    problem(" UPDATE t SET a = 1").should eq({"Only SELECT, WITH and EXPLAIN run here: this editor reads and never writes", 1})
    problem("SELECT 1; SELECT 2").should eq({"One statement at a time: a second one starts here", 10})
    problem("SELECT 'abc").should eq({"This ' is never closed", 7})
    problem("SELECT (1 + (2)").should eq({"This parenthesis is never closed", 7})
    problem("SELECT 1)").should eq({"This parenthesis closes nothing", 8})
    problem("SELECT 1 /* so").should eq({"This comment is never closed", 9})
    problem("SELECT * FROM t WHERE id = ?").should eq({"? stands for a value: write the value in its place", 27})
    problem("SELECT * FROM t WHERE id = $1", "postgres").should eq({"$1 stands for a value: write the value in its place", 27})
  end

  it "finds a write wherever it stands" do
    {
      "DELETE FROM users", "SELECT 1; DROP TABLE users", "WITH d AS (DELETE FROM users RETURNING *) SELECT * FROM d",
      "PRAGMA writable_schema = 1", "SELECT * INTO copy_of_users FROM users", "SELECT 1 INTO OUTFILE '/tmp/x'",
      "SELECT * FROM users FOR UPDATE", "EXPLAIN DELETE FROM users", "WITH x AS (SELECT 1) REPLACE INTO t SELECT * FROM x",
      "SELECT 1 /* */ ; /* */ delete from users",
    }.each { |sql| write?(sql).should be_true }
  end

  it "reads quotes as the database does, so that none hides a statement" do
    # MySQL and E'' end a string elsewhere than SQLite: `\\'` is a quote in the text.
    write?("SELECT 'a\\'b' ; DELETE FROM t WHERE x = '1'", "mysql").should be_true
    write?("SELECT 'a\\'b' FROM t", "mysql").should be_false
    write?("SELECT E'a\\'b' ; DELETE FROM t WHERE x = '1'", "postgres").should be_true
    write?("SELECT 1 # ' \n ; DELETE FROM t WHERE x = '1'", "mysql").should be_true
    write?("SELECT 1 ` ; DELETE FROM t ` ", "postgres").should be_true
    write?("SELECT $$ ; DELETE FROM t $$", "postgres").should be_true
    write?("SELECT [a ; delete] FROM t", "sqlite").should be_false
    write?("SELECT a[1] ; DELETE FROM t WHERE b[1] = 1", "postgres").should be_true
  end

  it "gives the statement without its comments, every character where it was" do
    check = Azu::SQLCheck.new("SELECT 1 -- it's one\n  , /* two */ 2 ;;")
    check.problem.should be_nil
    check.comments?.should be_true
    check.statement.should eq "SELECT 1            \n  ,           2"
    # A comment that one database reads and another does not never gets there.
    Azu::SQLCheck.new("SELECT 1 /*! , sleep(5) */", "mysql").statement.should eq "SELECT 1"
  end

  it "knows an operator from a placeholder" do
    problem("SELECT data ? 'key', created_at::date FROM t", "postgres").should be_nil
    problem("SELECT * FROM t WHERE id = :id").try(&.last).should eq 27
  end
end
