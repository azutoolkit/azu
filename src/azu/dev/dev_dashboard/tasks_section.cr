require "../tasks"

module Azu
  module Components
    module Dashboard
      # "Task Runner" tab: the tasks of `Azu::Dev.task` and their latest runs. `dashboard.js` starts one at
      # `<dashboard>/tasks/run` and follows its output at `<dashboard>/tasks/runs/<id>`.
      module TasksSection
        private def render_tasks : Nil
          tasks = Dev::Tasks.instance.definitions
          runs = Dev::Tasks.instance.runs
          card "Tasks", "play", meta: "#{tasks.size} defined" do
            if tasks.empty?
              empty_state "No tasks defined", "Define one with Azu::Dev.task \"name\", \"what it does\" do |task| ... end.", "play"
            else
              data_table "Tasks", ["Task", "Description", "Last run", ""] do
                tasks.sort_by(&.name).each { |task| render_task_row(task, runs.find { |run| run.task == task.name }) }
              end
            end
          end
          return if tasks.empty?
          card "Output", "terminal" do
            div id: "azd-task-result", class: "azd-sql-result", data_keep: nil, aria_live: "polite" do
              paragraph "Run a task to see its output here.", class: "azd-muted"
            end
          end
          render_task_runs(runs) unless runs.empty?
        end

        private def render_task_row(task : Dev::Tasks::Definition, last : Dev::TaskRun?) : Nil
          tr data_filter: "#{task.name} #{task.description}" do
            td task.name, class: "azd-mono"
            td task.description, class: "azd-wrap"
            td { last ? render_run_state(last) : text("never") }
            td do
              button "Run", type: "button", class: "azd-btn", data_action: "task-run", data_task: task.name, aria_label: "Run #{task.name}"
            end
          end
        end

        private def render_task_runs(runs : Array(Dev::TaskRun)) : Nil
          card "Recent runs", "clock", meta: "newest first" do
            data_table "Recent runs", ["Started", "Task", "State", "Duration", ""] do
              runs.each do |run|
                tr data_filter: "#{run.task} #{run.state}" do
                  td run.started_at.to_local.to_s("%H:%M:%S"), class: "azd-mono"
                  td run.task, class: "azd-mono"
                  td { render_run_state(run) }
                  td Format.ms(run.duration.total_milliseconds)
                  td do
                    button "Show output", type: "button", class: "azd-btn", data_action: "task-show", data_run: run.id
                  end
                end
              end
            end
          end
        end

        private def render_run_state(run : Dev::TaskRun) : Nil
          status = run.failed? ? Status::Bad : run.running? ? Status::Idle : Status::Good
          badge status, run.state
        end
      end
    end
  end
end
