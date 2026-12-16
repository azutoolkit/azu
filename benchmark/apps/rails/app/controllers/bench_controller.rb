class BenchController < ApplicationController
  # The contract's page is the whole document: no layout around the view.
  layout false

  ListItem = Struct.new(:id, :name, :price)

  def plaintext
    render plain: "Hello, World!"
  end

  def json
    render json: { message: "Hello, World!" }
  end

  def resource
    render json: { route: params[:route], id: params[:id] }
  end

  def template
    @items = (1..20).map { |i| ListItem.new(i, "Item #{i} & <co>", i * 7) }
  end

  def item
    render json: Item.find(params[:id])
  end

  def items
    render json: Item.order(:id).limit(20)
  end
end
