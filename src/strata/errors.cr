module Strata
  class Error < Exception
  end

  class ValidationError < Error
  end

  class PackError < Error
  end
end
