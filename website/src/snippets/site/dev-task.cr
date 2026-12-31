module Blog
  task "users:seed", "Create ten demo users" do |task|
    10.times do |i|
      user = User.create!(name: "Demo #{i + 1}")
      task.puts "created #{user.name}"
    end
  end
end
