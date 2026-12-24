class Post
  include CQL::ActiveRecord::Model(Int64)
  db_context BlogDB, :posts

  property title : String
  property views : Int32
  property published : Bool
end

popular = Post
  .where { (published == true) & (views >= 1_000) }
  .order(views: :desc)
  .limit(10)

popular.all.sum(&.views) # an Int32: rows come back as Post, columns with their types
