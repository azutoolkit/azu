require "../../spec_helper"

private alias Access = Azu::Access

private def person(roles = [] of String, permissions = [] of String, amr = [] of String, acr : String? = nil, provider : String? = nil) : Azu::Auth::Identity
  Azu::Auth::Identity.new("ada", roles: roles, permissions: permissions, mfa_verified: true, amr: amr, acr: acr, auth_provider: provider)
end

describe "Azu::Access::Requirement#&" do
  it "needs a role of each side" do
    both = Access.role(:admin) & Access.role(:viewer)
    both.satisfied_by?(person(roles: ["viewer"])).should be_false
    both.satisfied_by?(person(roles: ["admin"])).should be_false
    both.satisfied_by?(person(roles: ["viewer", "admin"])).should be_true
  end

  it "reads each side with the role hierarchy" do
    hierarchy = ["viewer", "operator", "admin"]
    [Access.role(:admin) & Access.role(:viewer), Access.role(:viewer) & Access.role(:admin)].each do |both|
      both.satisfied_by?(person(roles: ["operator"]), hierarchy).should be_false
      both.satisfied_by?(person(roles: ["admin"]), hierarchy).should be_true
    end
  end

  it "keeps the alternatives within one side" do
    both = Access.role(:editor, :author) & Access.role(:staff)
    both.satisfied_by?(person(roles: ["author", "staff"])).should be_true
    both.satisfied_by?(person(roles: ["author", "editor"])).should be_false
  end

  it "needs one permission of each side's any_permission" do
    both = Access.any_permission(:a, :b) & Access.any_scope(:c)
    both.satisfied_by?(person(permissions: ["c"])).should be_false
    both.satisfied_by?(person(permissions: ["a", "b"])).should be_false
    both.satisfied_by?(person(permissions: ["b", "c"])).should be_true
  end

  it "needs an authentication method of each side" do
    both = Access.mfa(:otp, :sms) & Access.mfa(:hwk)
    both.satisfied_by?(person(amr: ["hwk"])).should be_false
    both.satisfied_by?(person(amr: ["sms", "hwk"])).should be_true
  end

  it "keeps the social providers both sides accept" do
    both = Access.social(:google, :github) & Access.social("GitHub", :apple)
    both.auth_providers.should eq ["github"]
    both.satisfied_by?(person(provider: "github")).should be_true
    both.satisfied_by?(person(provider: "google")).should be_false
    both.satisfied_by?(person(provider: "apple")).should be_false
    (Access.social(:google) & Access.social).auth_providers.should eq ["google"]
  end

  it "refuses two sides nobody can satisfy" do
    expect_raises(ArgumentError, /google.*github/) { Access.social(:google) & Access.social(:github) }
    expect_raises(ArgumentError, /aal1.*aal2/) { Access.mfa(acr: "aal1") & Access.mfa(acr: "aal2") }
    (Access.mfa(acr: "aal2") & Access.mfa(acr: "AAL2")).acr.should eq "aal2"
    (Access.mfa(acr: "aal2") & Access.role(:admin)).acr.should eq "aal2"
  end

  it "holds over more than two" do
    all = Access.role(:a) & Access.role(:b) & Access.role(:c)
    all.satisfied_by?(person(roles: ["b", "c"])).should be_false
    all.satisfied_by?(person(roles: ["a", "b", "c"])).should be_true
    all.roles.should eq ["a", "b", "c"]
    all.role_groups.should eq [["a"], ["b"], ["c"]]
  end

  it "answers what both sides answer, for every pair" do
    rules = [
      Access.authenticated, Access.role(:a), Access.role(:b), Access.role(:a, :b), Access.permissions(:a), Access.any_permission(:a),
      Access.any_permission(:a, :b), Access.mfa, Access.mfa(:a), Access.mfa(:a, :b), Access.mfa(:b, acr: "x"), Access.social, Access.social(:a, :b),
      Access.role(:b) & Access.role(:a), Access.any_permission(:b) & Access.any_permission(:a),
    ]
    sets = [[] of String, ["a"], ["b"], ["a", "b"]]
    people = sets.flat_map do |held|
      sets.flat_map do |methods|
        [nil, "a", "b"].flat_map do |provider|
          [nil, "x"].map { |acr| person(held, held, methods, acr, provider) }
        end
      end
    end
    rules.each do |left|
      rules.each do |right|
        both = left & right
        people.each do |one|
          expected = left.satisfied_by?(one) && right.satisfied_by?(one)
          both.satisfied_by?(one).should eq(expected), "#{left.summary} & #{right.summary} for #{one.roles} #{one.amr} #{one.acr} #{one.auth_provider}"
        end
      end
    end
  end

  it "is equal by its groups" do
    rule = Access.role(:a) & Access.any_permission(:p)
    (rule & rule).should eq rule
    (rule & Access.authenticated).should eq rule
    (Access.authenticated & rule).should eq rule
    (Access.role(:a) & Access.role(:b)).should_not eq Access.role(:a, :b)
    (Access.role(:a) & Access.role(:b)).should eq(Access.role(:a) & Access.role(:b))
    (Access.role(:a) & Access.role(:b)).hash.should eq (Access.role(:a) & Access.role(:b)).hash
  end

  it "says each side in its summary" do
    (Access.role(:admin) & Access.role(:viewer)).summary.should eq "role `admin` and role `viewer`"
    (Access.any_permission(:a, :b) & Access.any_permission(:c)).summary.should eq "any permission of `a`, `b` and any permission of `c`"
    (Access.mfa(:otp) & Access.mfa(:hwk)).summary.should eq "MFA and AMR in `otp` and AMR in `hwk`"
    Access.role(:a, :b).summary.should eq "role in `a`, `b`"
  end

  it "does not change when the list it was made from does" do
    names = ["a"]
    rule = Access::Requirement.new(roles: names)
    names.clear
    rule.satisfied_by?(person).should be_false
  end
end

describe Azu::RouteOptions do
  it "needs every rule given to one call" do
    options = Azu::RouteOptions.new(requires: Access.role(:a), role: :b)
    options.requires.should eq(Access.role(:a) & Access.role(:b))
  end

  describe "#merge" do
    it "lets the inner layer's roles and acr replace the outer ones" do
      outer = Azu::RouteOptions.new(requires: Access.role(:admin) & Access.role(:staff) & Access.permissions(:p), acr: "aal1")
      merged = outer.merge(Azu::RouteOptions.new(role: :viewer, acr: "aal2")).requires || raise "no requirement"
      merged.role_groups.should eq [["viewer"]]
      merged.acr.should eq "aal2"
      merged.all_permissions.should eq ["p"]
      merged.mfa?.should be_true
    end

    it "keeps the outer roles and acr when the inner layer says nothing of them" do
      outer = Azu::RouteOptions.new(role: :admin, acr: "aal1")
      merged = outer.merge(Azu::RouteOptions.new(permissions: ["p"])).requires || raise "no requirement"
      merged.roles.should eq ["admin"]
      merged.acr.should eq "aal1"
    end

    it "needs the any_permission, amr and provider rules of both layers" do
      outer = Azu::RouteOptions.new(any_permission: ["a"], amr: ["otp"], social: [:google, :github])
      merged = outer.merge(Azu::RouteOptions.new(any_permission: ["b"], amr: ["hwk"], social: :github)).requires || raise "no requirement"
      merged.any_permission_groups.should eq [["a"], ["b"]]
      merged.amr_groups.should eq [["otp"], ["hwk"]]
      merged.auth_providers.should eq ["github"]
    end
  end
end
