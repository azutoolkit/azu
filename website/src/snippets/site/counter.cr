class Counter < Azu::Spark::Component
  mountable
  state count : Int32 = 0

  event def add(by : Int32 = 1) : Nil
    self.count += by
  end

  def render
    h2 "Clicks: #{count}"
    button "+1", **spark_click(:add)
    button "+10", **spark_click(:add, by: 10)
  end
end
